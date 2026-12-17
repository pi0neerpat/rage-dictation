import AppKit
import Darwin
import DictationCore
import ServiceManagement
import AudioToolbox
import CoreAudio
import Accelerate
import AVFoundation
import ApplicationServices

private let rightCommandDeviceMask: UInt64 = 0x10
private let leftCommandDeviceMask: UInt64 = 0x08

private let stateDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DICTATE_DIR"] ??
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/rage-dictation").path, isDirectory: true)

@main
struct RageDictation {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.contains("--vm-receiver") {
            runVMReceiver()
        }
        if CommandLine.arguments.contains("--transcribe") {
            guard CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--transcribe" else {
                fputs("Usage: RageDictation --transcribe audio.wav [--stream] [--backend local|remote] [--model name]\n", stderr)
                exit(2)
            }
            let status = transcribeFile(URL(fileURLWithPath: CommandLine.arguments[2]),
                                        stream: CommandLine.arguments.contains("--stream"))
            Transcriber.stopLocalServer()
            exit(status)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func transcribeFile(_ url: URL, stream: Bool) -> Int32 {
        do {
            let backend = Backend(rawValue: value("--backend") ?? "local") ?? .local
            let model = value("--model") ?? "ggml-base.en"
            let source = try AVAudioFile(forReading: url)
            let format = source.processingFormat
            guard let channels = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
                  let data = channels.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
            var samples: [Float] = []
            var segmentRanges: [(Int, Int)] = []
            var segmenter = Segmenter(sampleRate: Int(format.sampleRate)) { start, end, _ in
                segmentRanges.append((start, end))
            }
            while source.framePosition < source.length {
                try source.read(into: channels)
                let count = Int(channels.frameLength)
                guard count > 0 else { break }
                let first = samples.count
                for frame in 0..<count {
                    var value: Float = 0
                    for channel in 0..<Int(format.channelCount) { value += data[channel][frame] }
                    samples.append(value / Float(format.channelCount))
                }
                if stream {
                    var lower = 0
                    while lower < count {
                        let end = min(lower + 512, count)
                        var sum: Double = 0
                        for index in lower..<end { let value = Double(samples[first + index]); sum += value * value }
                        let rms = sqrt(sum / Double(end - lower))
                        segmenter.feed(frame: first + end, level: rms > 0 ? 20 * log10(rms) : -120,
                                       now: Double(first + end) / format.sampleRate)
                        lower = end
                    }
                }
            }
            guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            if stream {
                segmenter.flush(frame: samples.count, now: Double(samples.count) / format.sampleRate)
                let text = try segmentRanges.map { start, end in
                    try Transcriber.transcribe(samples: Array(samples[start..<end]), sampleRate: Int(format.sampleRate),
                                               backend: backend, model: model, stateDirectory: stateDirectory).text
                }.filter { !$0.isEmpty }.joined(separator: " ")
                print(text)
            } else {
                print(try Transcriber.transcribe(samples: samples, sampleRate: Int(format.sampleRate),
                                                backend: backend, model: model, stateDirectory: stateDirectory).text)
            }
            return 0
        } catch {
            fputs("Rage Dictation: \(error)\n", stderr)
            return 1
        }
    }

    private static func value(_ flag: String) -> String? {
        guard let index = CommandLine.arguments.firstIndex(of: flag), index + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[index + 1]
    }

    private static func runVMReceiver() -> Never {
        let host = value("--host") ?? VMBridge.defaultHost
        let port: UInt16
        if let rawPort = value("--port") {
            guard let parsed = UInt16(rawPort), parsed > 0 else {
                fputs("Rage Dictation VM receiver: invalid --port \(rawPort)\n", stderr)
                exit(2)
            }
            port = parsed
        } else {
            port = VMBridge.defaultPort
        }
        if !AXIsProcessTrusted() {
            fputs("Rage Dictation VM receiver: Accessibility access is not enabled yet. Enable Rage Dictation in System Settings → Privacy & Security → Accessibility.\n", stderr)
        }
        fputs("Rage Dictation VM receiver: connecting to \(host):\(port)\n", stderr)
        let client = VMBridgeClient(host: host, port: port) { text in
            DispatchQueue.main.async { UnicodeTyper.type(text) }
        }
        var signalSources: [DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                client.stop()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
        client.start()
        withExtendedLifetime((client, signalSources)) {
            RunLoop.main.run()
        }
        exit(0)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults: UserDefaults = {
        if let index = CommandLine.arguments.firstIndex(of: "--defaults-suite"), index + 1 < CommandLine.arguments.count,
           let suite = UserDefaults(suiteName: CommandLine.arguments[index + 1]) { return suite }
        return .standard
    }()
    private var item: NSStatusItem!
    private var hotkey: Any?
    private var audioQueue: AudioQueueRef?
    private let callbackQueue = DispatchQueue(label: "rage-dictation.capture")
    private let streamQueue = DispatchQueue(label: "rage-dictation.transcription")
    private var transcript: [String] = []
    private var lastWaveUpdate = 0.0
    private var waveNoiseFloor = -45.0
    private var waveSmoothedLevel = 0.0
    private var waveLastLevelTime: TimeInterval?
    private var waveNextScroll = 0.0
    private var waveHeights = Array(repeating: 2.0, count: 24)
    private var samples: [Float] = []
    private var captureSampleRate = 48_000
    private let captureLock = NSLock()
    private var segmenter: Segmenter?
    private var panel: NSPanel?
    private var releasedAt: Date?
    private var isRecording = false
    private var takeInFlight = false
    private var wasHotkeyDown = false
    private var takeBackend: Backend = .local
    private var takeModel = "ggml-base.en"
    private var takeStreaming = true
    private var vmBridge: VMBridgeServer?

    private var backend: Backend { Backend(rawValue: defaults.string(forKey: "backend") ?? "local") ?? .local }
    private var models: [String] {
        if backend == .remote {
            return ["ggml-base.en", "ggml-tiny.en", "ggml-small.en", "ggml-large-v3-turbo-q5_0"]
        }
        let directory = stateDirectory.appendingPathComponent("models", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }
            .map { String($0.dropLast(4)) }.sorted()
    }
    private var model: String {
        let available = models
        if let selection = defaults.string(forKey: "model.\(backend.rawValue)"), available.contains(selection) { return selection }
        if available.contains("ggml-base.en") { return "ggml-base.en" }
        return available.first ?? "ggml-base.en"
    }
    private var streaming: Bool { defaults.object(forKey: "streaming") as? Bool ?? true }
    private var vmBridgeEnabled: Bool { defaults.bool(forKey: "vmBridgeEnabled") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let icon = Bundle.main.url(forResource: "rage-menu-template", withExtension: "tiff")
            if let icon, let image = NSImage(contentsOf: icon) {
                image.isTemplate = true
                button.image = image
            } else { button.title = "Rage Dictation" }
            button.toolTip = "Rage Dictation"
        }
        updateVMBridge()
        item.menu = makeMenu()
        if !CommandLine.arguments.contains("--no-hotkey") {
            installHotkey()
            requestPermissions()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        vmBridge?.stop()
        vmBridge = nil
        DispatchQueue.global(qos: .userInitiated).async {
            Transcriber.stopLocalServer()
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        vmBridge?.stop()
        vmBridge = nil
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let stream = NSMenuItem(title: "Streaming", action: #selector(toggleStreaming), keyEquivalent: "")
        stream.state = streaming ? .on : .off
        menu.addItem(stream)
        let bridgeTitle = vmBridgeEnabled && (vmBridge?.isConnected == true)
            ? "VM Bridge (Tart) — Connected"
            : "VM Bridge (Tart)"
        let bridgeItem = NSMenuItem(title: bridgeTitle, action: #selector(toggleVMBridge), keyEquivalent: "")
        bridgeItem.state = vmBridgeEnabled ? .on : .off
        menu.addItem(bridgeItem)
        menu.addItem(NSMenuItem(title: "Backend", action: nil, keyEquivalent: ""))
        for choice in [Backend.local, .remote] {
            let option = NSMenuItem(title: choice == .local ? "Local Whisper" : "Remote Whisper", action: #selector(selectBackend(_:)), keyEquivalent: "")
            option.representedObject = choice.rawValue
            option.state = backend == choice ? .on : .off
            menu.addItem(option)
        }
        menu.addItem(NSMenuItem(title: "Model", action: nil, keyEquivalent: ""))
        let selectedModel = model
        for name in models {
            let option = NSMenuItem(title: name, action: #selector(selectModel(_:)), keyEquivalent: "")
            option.representedObject = name
            option.state = selectedModel == name ? .on : .off
            menu.addItem(option)
        }
        menu.addItem(NSMenuItem(title: "Last: \(defaults.string(forKey: "last") ?? "—")", action: nil, keyEquivalent: ""))
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Rage Dictation", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func toggleStreaming() { defaults.set(!streaming, forKey: "streaming"); item.menu = makeMenu() }
    @objc private func toggleVMBridge() {
        defaults.set(!vmBridgeEnabled, forKey: "vmBridgeEnabled")
        updateVMBridge()
        item.menu = makeMenu()
    }
    private func updateVMBridge() {
        if vmBridgeEnabled {
            if vmBridge == nil {
                let server = VMBridgeServer { [weak self] _ in
                    guard let self else { return }
                    self.item.menu = self.makeMenu()
                }
                server.start()
                vmBridge = server
            }
        } else {
            vmBridge?.stop()
            vmBridge = nil
        }
    }
    @objc private func selectBackend(_ sender: NSMenuItem) { defaults.set(sender.representedObject as? String, forKey: "backend"); item.menu = makeMenu() }
    @objc private func selectModel(_ sender: NSMenuItem) {
        defaults.set(sender.representedObject as? String, forKey: "model.\(backend.rawValue)")
        item.menu = makeMenu()
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { showError("Login setting failed", detail: error.localizedDescription) }
        item.menu = makeMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func installHotkey() {
        hotkey = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            guard let self, let cgEvent = event.cgEvent,
                  cgEvent.getIntegerValueField(.eventSourceUserData) != UnicodeTyper.eventTag else { return }
            let flags = cgEvent.flags
            let rightCommand = flags.rawValue & rightCommandDeviceMask != 0
                && flags.rawValue & leftCommandDeviceMask == 0
            let otherModifiers = flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty
            if event.type == .flagsChanged && event.keyCode == 54 {
                let down = rightCommand && otherModifiers
                if down && !self.wasHotkeyDown { self.beginRecording() }
                if !down && self.wasHotkeyDown { self.endRecording() }
                self.wasHotkeyDown = down
            } else if self.wasHotkeyDown && (event.type == .keyDown || event.type == .flagsChanged) {
                self.wasHotkeyDown = false
                self.endRecording()
            }
        }
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if !granted { DispatchQueue.main.async { self.showError("Microphone access required", detail: "Enable Rage Dictation in System Settings → Privacy & Security → Microphone.") } }
        }
        if !AXIsProcessTrusted() {
            let alert = NSAlert()
            alert.messageText = "Accessibility access required"
            alert.informativeText = "Enable Rage Dictation in System Settings → Privacy & Security → Accessibility to type transcripts at the cursor."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
    }

    private func beginRecording() {
        guard !isRecording, !takeInFlight else { return }
        isRecording = true
        takeInFlight = true
        takeBackend = backend
        takeModel = model
        takeStreaming = streaming
        samples.removeAll(keepingCapacity: true)
        showPanel("Listening")
        do {
            var format = AudioStreamBasicDescription(mSampleRate: defaultInputSampleRate(),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            captureSampleRate = Int(format.mSampleRate)
            transcript.removeAll(keepingCapacity: true)
            waveNoiseFloor = -45
            waveSmoothedLevel = 0
            waveLastLevelTime = nil
            waveNextScroll = 0
            waveHeights = Array(repeating: 2, count: 24)
            segmenter = Segmenter(sampleRate: captureSampleRate) { [weak self] start, end, _ in
                self?.submitSegment(start: start, end: end)
            }
            let status = AudioQueueNewInputWithDispatchQueue(&audioQueue, &format, 0, callbackQueue) { [weak self] queue, buffer, timestamp, _, _ in
                guard let self else { return }
                let frames = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
                guard frames > 0 else { _ = AudioQueueEnqueueBuffer(queue, buffer, 0, nil); return }
                let data = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
                var rms: Float = 0
                vDSP_rmsqv(data, 1, &rms, vDSP_Length(frames))
                let level = rms > 0 ? 20 * log10(Double(rms)) : -120
                self.captureLock.lock()
                self.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: frames))
                let now = timestamp.pointee.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: timestamp.pointee.mHostTime) : ProcessInfo.processInfo.systemUptime
                self.segmenter?.feed(frame: self.samples.count, level: level, now: now)
                let current = ProcessInfo.processInfo.systemUptime
                let elapsed = self.waveLastLevelTime.map { now - $0 } ?? 0
                self.waveLastLevelTime = now
                if level > -120 { self.waveNoiseFloor = min(level, self.waveNoiseFloor + elapsed, -22) }
                let gate = self.waveNoiseFloor + 6
                let target = pow(min(1, max(0, (level - gate) / (-15 - gate))), 2)
                self.waveSmoothedLevel = max(target, target + (self.waveSmoothedLevel - target) * exp(-elapsed / 0.09))
                self.waveHeights[23] = 2 + floor(24 * self.waveSmoothedLevel + 0.5)
                if current >= self.waveNextScroll {
                    self.waveNextScroll = current + 1 / 14
                    for index in 0..<23 { self.waveHeights[index] = self.waveHeights[index + 1] }
                    let heights = self.waveHeights
                    DispatchQueue.main.async { (self.panel?.contentView as? WaveformView)?.heights = heights }
                }
                self.captureLock.unlock()
                _ = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            }
            guard status == noErr, let queue = audioQueue else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            for _ in 0..<12 {
                var buffer: AudioQueueBufferRef?
                let allocated = AudioQueueAllocateBuffer(queue, 512 * format.mBytesPerFrame, &buffer)
                guard allocated == noErr, let buffer else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(allocated)) }
                let enqueued = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
                guard enqueued == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(enqueued)) }
            }
            let started = AudioQueueStart(queue, nil)
            guard started == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(started)) }
        } catch { endRecording(); takeInFlight = false; showError("Could not start microphone", detail: error.localizedDescription) }
    }

    private func defaultInputSampleRate() -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var rate: Float64 = 0
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr {
            address.mSelector = kAudioDevicePropertyNominalSampleRate
            size = UInt32(MemoryLayout<Float64>.size)
            _ = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        }
        return rate > 0 ? rate : 48_000
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        releasedAt = Date()
        if let audioQueue {
            _ = AudioQueueStop(audioQueue, true)
            _ = AudioQueueDispose(audioQueue, true)
            self.audioQueue = nil
        }
        captureLock.lock()
        segmenter?.flush(frame: samples.count, now: ProcessInfo.processInfo.systemUptime)
        let audio = samples
        let rate = captureSampleRate
        let streamingEnabled = takeStreaming
        captureLock.unlock()
        guard !audio.isEmpty else { panel?.orderOut(nil); takeInFlight = false; return }
        showPanel("Transcribing…")
        if streamingEnabled {
            streamQueue.async {
                DispatchQueue.main.async {
                    let wholeTake = self.transcript.joined(separator: " ")
                    self.copyTake(wholeTake)
                    self.defaults.set(String(format: "%.1f s", Date().timeIntervalSince(self.releasedAt ?? Date())), forKey: "last")
                    self.panel?.orderOut(nil)
                    self.takeInFlight = false
                    self.item.menu = self.makeMenu()
                }
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, backend: self.takeBackend, model: self.takeModel, stateDirectory: stateDirectory)
                    DispatchQueue.main.async {
                        self.defaults.set(String(format: "%.1f s", result.elapsed), forKey: "last")
                        self.transcript = result.text.isEmpty ? [] : [result.text]
                        self.type(result.text)
                        self.copyTake(result.text)
                        self.panel?.orderOut(nil)
                        self.takeInFlight = false
                        self.item.menu = self.makeMenu()
                    }
                } catch { DispatchQueue.main.async { self.showError("Transcription failed", detail: error.localizedDescription); self.panel?.orderOut(nil); self.takeInFlight = false; self.item.menu = self.makeMenu() } }
            }
        }
    }

    private func submitSegment(start: Int, end: Int) {
        guard takeStreaming, end > start, start >= 0, end <= samples.count else { return }
        let audio = Array(samples[start..<end])
        let rate = captureSampleRate
        streamQueue.async {
            do {
                let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, backend: self.takeBackend, model: self.takeModel, stateDirectory: stateDirectory)
                guard !result.text.isEmpty else { return }
                DispatchQueue.main.async {
                    let prefix = self.transcript.isEmpty ? "" : " "
                    self.transcript.append(result.text)
                    self.type(prefix + result.text)
                }
            } catch {
                DispatchQueue.main.async { self.showError("Transcription failed", detail: error.localizedDescription) }
            }
        }
    }

    private func type(_ text: String) {
        guard !text.isEmpty else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        if UnicodeTyper.isTartVM(bundleIdentifier: frontmost?.bundleIdentifier,
                                 localizedName: frontmost?.localizedName,
                                 executableName: frontmost?.executableURL?.lastPathComponent) {
            _ = vmBridge?.send(text)
            return
        }
        UnicodeTyper.type(text)
    }

    private func copyTake(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showPanel(_ text: String) {
        let screen = NSScreen.main?.frame ?? .zero
        let rect = NSRect(x: screen.midX - 84, y: screen.minY + 80, width: 168, height: 44)
        if let panel, let view = panel.contentView as? WaveformView {
            view.message = text == "Listening" ? nil : text
            panel.setFrameOrigin(rect.origin)
            panel.orderFrontRegardless()
            return
        }
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let view = WaveformView(frame: panel.contentView!.bounds)
        view.message = text == "Listening" ? nil : text
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func showError(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}


final class WaveformView: NSView {
    var heights = Array(repeating: 2.0, count: 24) { didSet { needsDisplay = true } }
    var message: String? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.1, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        if let message {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
            let size = message.size(withAttributes: attributes)
            message.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            return
        }
        NSColor.white.setFill()
        for (index, height) in heights.enumerated() {
            let bar = NSRect(x: 13 + Double(index) * 6, y: (bounds.height - height) / 2, width: 3, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
