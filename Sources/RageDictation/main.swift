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

struct RageDictation {
    @MainActor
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
            let model = value("--model") ?? ModelCatalog.defaultModelName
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

MainActor.assumeIsolated { RageDictation.main() }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults: UserDefaults = {
        if let index = CommandLine.arguments.firstIndex(of: "--defaults-suite"), index + 1 < CommandLine.arguments.count,
           let suite = UserDefaults(suiteName: CommandLine.arguments[index + 1]) { return suite }
        return .standard
    }()
    private var item: NSStatusItem!
    private let statusMenu = NSMenu()
    private var hotkey: Any?
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var hotkeyUpgradeTimer: Timer?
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
    private var sampleBaseFrame = 0
    private var captureSampleRate = 48_000
    private let captureLock = NSLock()
    private var segmenter: Segmenter?
    private var panel: NSPanel?
    private var pendingPanelWorkItem: DispatchWorkItem?
    private var releasedAt: Date?
    private var isRecording = false
    private var isHandsFree = false
    private var activeTakeID: UInt64 = 0
    private var hotkeyState = HotkeyStateMachine()
    private var takeBackend: Backend = .local
    private var takeModel = ModelCatalog.defaultModelName
    private var takeStreaming = true
    private var vmBridge: VMBridgeServer?
    private let downloader = ModelDownloader()
    private var modelMenuItems: [String: NSMenuItem] = [:]
    private var downloadError: String?
    private var settingsWindowController: SettingsWindowController?
    private var lastErrorMessage: String?
    private var isShowingError = false

    private var modelsDirectory: URL { stateDirectory.appendingPathComponent("models", isDirectory: true) }
    private var backend: Backend { Backend(rawValue: defaults.string(forKey: "backend") ?? "local") ?? .local }
    private var remoteModels: [String] {
        ["ggml-large-v3-turbo-q5_0", "ggml-small.en", "ggml-base.en", "ggml-tiny.en"]
    }
    private var localModel: String {
        let name = ModelCatalog.resolveInitialLocalModel(savedName: defaults.string(forKey: "model.local"), modelsDir: modelsDirectory)
        return name.hasSuffix(".bin") ? String(name.dropLast(4)) : name
    }
    private var model: String {
        if backend == .remote {
            let available = remoteModels
            if let selection = defaults.string(forKey: "model.remote"), available.contains(selection) { return selection }
            return available.first ?? ModelCatalog.defaultModelName
        }
        return localModel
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
        statusMenu.delegate = self
        populateMenu(statusMenu)
        item.menu = statusMenu
        if !CommandLine.arguments.contains("--no-hotkey") {
            installHotkey()
            requestPermissions()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        cancelPendingPanel()
        downloader.cancel()
        vmBridge?.stop()
        vmBridge = nil
        stopHotkeyMonitoring()
        DispatchQueue.global(qos: .userInitiated).async {
            Transcriber.stopLocalServer()
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelPendingPanel()
        downloader.cancel()
        vmBridge?.stop()
        vmBridge = nil
        stopHotkeyMonitoring()
    }

    func menuWillOpen(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func refreshMenu() {
        populateMenu(statusMenu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        modelMenuItems.removeAll(keepingCapacity: true)
        if !AXIsProcessTrusted() {
            menu.addItem(NSMenuItem(title: "⚠️ Grant Accessibility to Type — Open Settings", action: #selector(openAccessibilitySettings), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        if isHandsFree {
            menu.addItem(NSMenuItem(title: "Stop Hands-Free Recording", action: #selector(stopHandsFreeFromMenu), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        if let lastErrorMessage {
            let errItem = NSMenuItem(title: "Last error: \(lastErrorMessage)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
            menu.addItem(.separator())
        }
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
        let backends: [Backend] = FileManager.default.fileExists(atPath: "/Volumes/My Shared Files/VMShare/.host-media/client.json")
            ? [.local, .remote] : [.local]
        for choice in backends {
            let option = NSMenuItem(title: choice == .local ? "Local Whisper" : "Remote Whisper", action: #selector(selectBackend(_:)), keyEquivalent: "")
            option.representedObject = choice.rawValue
            option.state = backend == choice ? .on : .off
            menu.addItem(option)
        }
        menu.addItem(NSMenuItem(title: "Model", action: nil, keyEquivalent: ""))
        let selectedModel = model
        if backend == .remote {
            for name in remoteModels {
                let option = NSMenuItem(title: name, action: #selector(selectModel(_:)), keyEquivalent: "")
                option.representedObject = name
                option.state = selectedModel == name ? .on : .off
                menu.addItem(option)
            }
        } else {
            let activeDownload = downloader.activeModelName
            let activeProgress = downloader.activeProgress
            for entry in ModelCatalog.availableLocalModels(modelsDir: modelsDirectory) {
                let installed = ModelCatalog.isInstalled(name: entry.name, modelsDir: modelsDirectory)
                let title: String
                let enabled: Bool
                if activeDownload == entry.name {
                    title = "\(entry.displayName) — Downloading \(Int((activeProgress * 100).rounded()))%"
                    enabled = false
                } else if installed {
                    title = entry.sizeLabel == "Local" ? entry.displayName : "\(entry.displayName) (\(entry.sizeLabel))"
                    enabled = true
                } else {
                    title = "\(entry.displayName) — Download (\(entry.sizeLabel))"
                    enabled = activeDownload == nil
                }
                let option = NSMenuItem(title: title, action: #selector(selectModel(_:)), keyEquivalent: "")
                option.representedObject = entry.name
                option.state = (installed && selectedModel == entry.name) ? .on : .off
                option.isEnabled = enabled
                menu.addItem(option)
                modelMenuItems[entry.name] = option
            }
            if let downloadError {
                let errItem = NSMenuItem(title: downloadError, action: nil, keyEquivalent: "")
                errItem.isEnabled = false
                menu.addItem(errItem)
            }
        }
        menu.addItem(NSMenuItem(title: "Last: \(defaults.string(forKey: "last") ?? "—")", action: nil, keyEquivalent: ""))
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Manage Models…", action: #selector(openModels), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "About Rage Dictation…", action: #selector(openAbout), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Rage Dictation", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        updateStatusButton()
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateStatusButton() {
        guard let button = item?.button else { return }
        button.toolTip = isHandsFree ? "Rage Dictation — Hands-Free Listening (tap Right ⌘ to stop)" : "Rage Dictation"
        button.contentTintColor = isHandsFree ? NSColor.systemGreen : nil
    }

    @objc private func stopHandsFreeFromMenu() {
        hotkeyState.reset()
        endRecording()
    }
    @objc private func toggleStreaming() { defaults.set(!streaming, forKey: "streaming"); refreshMenu() }
    @objc private func toggleVMBridge() {
        defaults.set(!vmBridgeEnabled, forKey: "vmBridgeEnabled")
        updateVMBridge()
        refreshMenu()
    }
    private func updateVMBridge() {
        if vmBridgeEnabled {
            if vmBridge == nil {
                let server = VMBridgeServer { [weak self] _ in
                    self?.refreshMenu()
                }
                server.start()
                vmBridge = server
            }
        } else {
            vmBridge?.stop()
            vmBridge = nil
        }
    }
    @objc private func selectBackend(_ sender: NSMenuItem) { defaults.set(sender.representedObject as? String, forKey: "backend"); refreshMenu() }

    @MainActor @objc private func openModels() { showSettings(.models) }
    @MainActor @objc private func openAbout() { showSettings(.about) }

    @MainActor
    private func showSettings(_ tab: SettingsTab) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                modelsDir: modelsDirectory,
                select: { [weak self] in self?.selectLocalModel($0) },
                download: { [weak self] in self?.startModelDownload($0) },
                cancel: { [weak self] in self?.cancelModelDownload() },
                delete: { [weak self] in self?.deleteLocalModel($0) }
            )
        }
        refreshSettings()
        settingsWindowController?.show(tab)
    }

    @MainActor
    private func refreshSettings() {
        settingsWindowController?.refresh(
            activeModelName: localModel,
            downloadingModelName: downloader.activeModelName,
            downloadProgress: downloader.activeProgress,
            downloadError: downloadError
        )
    }

    @MainActor
    private func refreshModelControls() {
        refreshMenu()
        refreshSettings()
    }

    @MainActor @objc private func selectModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if backend == .remote {
            defaults.set(name, forKey: "model.remote")
            refreshMenu()
            return
        }
        if ModelCatalog.isInstalled(name: name, modelsDir: modelsDirectory) {
            selectLocalModel(name)
        } else if let entry = ModelCatalog.builtIn.first(where: { $0.name == name }) {
            startModelDownload(entry)
        }
    }

    @MainActor
    private func selectLocalModel(_ name: String) {
        guard ModelCatalog.isInstalled(name: name, modelsDir: modelsDirectory) else {
            refreshModelControls()
            return
        }
        defaults.set(name, forKey: "model.local")
        downloadError = nil
        refreshModelControls()
        DispatchQueue.global(qos: .utility).async {
            Transcriber.prewarmLocalServer(model: name, stateDirectory: stateDirectory)
        }
    }

    @MainActor
    private func startModelDownload(_ entry: WhisperModel) {
        guard downloader.activeModelName == nil else { return }
        if ModelCatalog.isInstalled(name: entry.name, modelsDir: modelsDirectory) {
            selectLocalModel(entry.name)
            return
        }
        downloadError = nil
        downloader.download(
            model: entry,
            to: modelsDirectory,
            onProgress: { [weak self] progress in
                guard let self else { return }
                let pct = Int((progress * 100).rounded())
                self.modelMenuItems[entry.name]?.title = "\(entry.displayName) — Downloading \(pct)%"
                self.refreshSettings()
            },
            onComplete: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.selectLocalModel(entry.name)
                case .failure(let error):
                    self.downloadError = (error as? URLError)?.code == .cancelled
                        ? nil : "Download error: \(error.localizedDescription)"
                    self.refreshModelControls()
                }
            }
        )
        refreshModelControls()
    }

    private func cancelModelDownload() {
        downloader.cancel()
    }

    @MainActor
    private func deleteLocalModel(_ name: String) {
        guard downloader.activeModelName != name else { return }
        let wasActive = localModel == name
        do {
            let fallback = try ModelCatalog.deleteModel(named: name, in: modelsDirectory)
            downloadError = nil
            if wasActive {
                defaults.set(fallback, forKey: "model.local")
                if ModelCatalog.isInstalled(name: fallback, modelsDir: modelsDirectory) {
                    selectLocalModel(fallback)
                    return
                }
            }
        } catch {
            downloadError = "Couldn’t delete model: \(error.localizedDescription)"
        }
        refreshModelControls()
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { showError("Login setting failed", detail: error.localizedDescription) }
        refreshMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func installHotkey() {
        guard !installEventTap() else { return }
        installFallbackHotkeyMonitor()
        hotkeyUpgradeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, AXIsProcessTrusted(), self.installEventTap() else { return }
            timer.invalidate()
            self.hotkeyUpgradeTimer = nil
            if let hotkey = self.hotkey { NSEvent.removeMonitor(hotkey); self.hotkey = nil }
        }
    }

    private func installEventTap() -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        for location: CGEventTapLocation in [.cghidEventTap, .cgSessionEventTap] {
            guard let tap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                              callback: { _, type, event, refcon in
                                                  guard let refcon else { return Unmanaged.passUnretained(event) }
                                                  let app = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
                                                  return app.handleHotkeyEventTap(type: type, event: event)
                                              }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { continue }
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                CFMachPortInvalidate(tap)
                continue
            }
            eventTap = tap
            eventTapSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }
        return false
    }

    private func installFallbackHotkeyMonitor() {
        hotkey = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            guard let self, let cgEvent = event.cgEvent,
                  cgEvent.getIntegerValueField(.eventSourceUserData) != UnicodeTyper.syntheticEventTag else { return }
            self.handleHotkeyEvent(type: event.type, keyCode: Int(event.keyCode),
                                   flags: cgEvent.flags, timestamp: event.timestamp)
        }
    }

    private func handleHotkeyEventTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.eventSourceUserData) != UnicodeTyper.syntheticEventTag else {
            return Unmanaged.passUnretained(event)
        }
        let eventType: NSEvent.EventType
        switch type {
        case .flagsChanged: eventType = .flagsChanged
        case .keyDown: eventType = .keyDown
        case .keyUp: eventType = .keyUp
        default: return Unmanaged.passUnretained(event)
        }
        let decision = handleHotkeyEvent(type: eventType, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                                         flags: event.flags, timestamp: Double(event.timestamp) / 1_000_000_000)
        return decision.consumeEvent ? nil : Unmanaged.passUnretained(event)
    }

    @discardableResult
    private func handleHotkeyEvent(type: NSEvent.EventType, keyCode: Int, flags: CGEventFlags,
                                   timestamp: TimeInterval) -> HotkeyDecision {
        let rightCommandHeld = flags.rawValue & rightCommandDeviceMask != 0
        let hasNoOtherModifiers = flags.rawValue & leftCommandDeviceMask == 0
            && flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty
        let decision: HotkeyDecision
        if type == .flagsChanged && keyCode == 54 {
            if !rightCommandHeld {
                decision = hotkeyState.rightCommandUp(at: timestamp)
            } else if hasNoOtherModifiers {
                decision = hotkeyState.rightCommandDown(at: timestamp)
            } else {
                decision = hotkeyState.otherKeyOrModifierPressed(at: timestamp)
            }
        } else if type == .keyDown || type == .flagsChanged {
            decision = hotkeyState.otherKeyOrModifierPressed(at: timestamp)
        } else {
            return HotkeyDecision(action: .none, consumeEvent: false)
        }
        if decision.action != .none {
            DispatchQueue.main.async { [weak self] in self?.handleHotkeyAction(decision.action) }
        }
        return decision
    }

    private func stopHotkeyMonitoring() {
        hotkeyUpgradeTimer?.invalidate()
        hotkeyUpgradeTimer = nil
        if let hotkey { NSEvent.removeMonitor(hotkey); self.hotkey = nil }
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false); CFMachPortInvalidate(eventTap); self.eventTap = nil }
        if let eventTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes); self.eventTapSource = nil }
    }

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .none:
            break
        case .startRecording(let handsFree):
            beginRecording(handsFree: handsFree)
        case .stopRecording:
            endRecording()
        case .cancelQuickTap:
            cancelQuickTap()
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

    private func cancelPendingPanel() {
        pendingPanelWorkItem?.cancel()
        pendingPanelWorkItem = nil
    }

    private func beginRecording(handsFree: Bool = false) {
        guard !isRecording else { return }
        cancelPendingPanel()
        activeTakeID &+= 1
        let takeID = activeTakeID
        isRecording = true
        isHandsFree = handsFree
        takeBackend = backend
        takeModel = model
        takeStreaming = handsFree ? true : streaming
        captureLock.lock()
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        captureLock.unlock()
        lastErrorMessage = nil
        refreshMenu()
        if handsFree {
            showPanel("Listening", handsFree: true)
        } else {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.isRecording, self.activeTakeID == takeID, !self.isHandsFree else { return }
                self.pendingPanelWorkItem = nil
                self.showPanel("Listening", handsFree: false)
            }
            pendingPanelWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + hotkeyState.maxTapDuration, execute: workItem)
        }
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
                self?.submitSegment(start: start, end: end, takeID: takeID)
            }
            let streamingForTake = takeStreaming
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
                let totalFrames = self.sampleBaseFrame + self.samples.count
                let now = timestamp.pointee.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: timestamp.pointee.mHostTime) : ProcessInfo.processInfo.systemUptime
                self.segmenter?.feed(frame: totalFrames, level: level, now: now)
                if streamingForTake {
                    let maxRetained = self.captureSampleRate * 15
                    if self.samples.count > maxRetained {
                        let drop = self.samples.count - maxRetained
                        self.samples.removeFirst(drop)
                        self.sampleBaseFrame += drop
                    }
                }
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
        } catch {
            hotkeyState.reset()
            cancelQuickTap()
            showError("Could not start microphone", detail: error.localizedDescription)
        }
    }

    private func cancelQuickTap() {
        guard isRecording else { return }
        cancelPendingPanel()
        activeTakeID &+= 1
        isRecording = false
        isHandsFree = false
        if let audioQueue {
            _ = AudioQueueStop(audioQueue, true)
            _ = AudioQueueDispose(audioQueue, true)
            self.audioQueue = nil
        }
        captureLock.lock()
        segmenter = nil
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        captureLock.unlock()
        panel?.orderOut(nil)
        refreshMenu()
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
        cancelPendingPanel()
        let takeID = activeTakeID
        isRecording = false
        isHandsFree = false
        releasedAt = Date()
        if let audioQueue {
            _ = AudioQueueStop(audioQueue, true)
            _ = AudioQueueDispose(audioQueue, true)
            self.audioQueue = nil
        }
        captureLock.lock()
        let totalFrames = sampleBaseFrame + samples.count
        segmenter?.flush(frame: totalFrames, now: ProcessInfo.processInfo.systemUptime)
        let audio = takeStreaming ? [] : samples
        let rate = captureSampleRate
        let streamingEnabled = takeStreaming
        let backendForTake = takeBackend
        let modelForTake = takeModel
        segmenter = nil
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        captureLock.unlock()
        refreshMenu()
        guard totalFrames > 0 else { panel?.orderOut(nil); return }
        showPanel("Transcribing…", handsFree: false)
        if streamingEnabled {
            streamQueue.async {
                DispatchQueue.main.async {
                    guard self.activeTakeID == takeID else { return }
                    let wholeTake = self.transcript.joined(separator: " ")
                    self.copyTake(wholeTake)
                    self.defaults.set(String(format: "%.1f s", Date().timeIntervalSince(self.releasedAt ?? Date())), forKey: "last")
                    self.panel?.orderOut(nil)
                    self.refreshMenu()
                }
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, backend: backendForTake, model: modelForTake, stateDirectory: stateDirectory)
                    DispatchQueue.main.async {
                        guard self.activeTakeID == takeID else { return }
                        self.defaults.set(String(format: "%.1f s", result.elapsed), forKey: "last")
                        self.transcript = result.text.isEmpty ? [] : [result.text]
                        self.type(result.text)
                        self.copyTake(result.text)
                        self.panel?.orderOut(nil)
                        self.refreshMenu()
                    }
                } catch {
                    self.logMessage("transcribe failed backend=\(backendForTake.rawValue) model=\(modelForTake) error=\(error.localizedDescription)")
                    DispatchQueue.main.async {
                        guard self.activeTakeID == takeID else { return }
                        self.showError("Transcription failed", detail: error.localizedDescription)
                        self.refreshMenu()
                    }
                }
            }
        }
    }

    private func submitSegment(start: Int, end: Int, takeID: UInt64) {
        let lower = max(0, start - sampleBaseFrame)
        let upper = min(samples.count, end - sampleBaseFrame)
        guard takeStreaming, upper > lower else { return }
        let audio = Array(samples[lower..<upper])
        samples.removeFirst(upper)
        sampleBaseFrame += upper
        let rate = captureSampleRate
        let backendForTake = takeBackend
        let modelForTake = takeModel
        streamQueue.async {
            do {
                let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, backend: backendForTake, model: modelForTake, stateDirectory: stateDirectory)
                guard !result.text.isEmpty else { return }
                DispatchQueue.main.async {
                    guard self.activeTakeID == takeID else { return }
                    let prefix = self.transcript.isEmpty ? "" : " "
                    self.transcript.append(result.text)
                    self.type(prefix + result.text)
                }
            } catch {
                self.logMessage("stream segment failed backend=\(backendForTake.rawValue) model=\(modelForTake) error=\(error.localizedDescription)")
                DispatchQueue.main.async {
                    guard self.activeTakeID == takeID else { return }
                    self.showError("Transcription failed", detail: error.localizedDescription)
                }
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
        if !AXIsProcessTrusted() {
            logMessage("local type skipped: Accessibility permission not granted (AXIsProcessTrusted=false)")
            refreshMenu()
        }
        UnicodeTyper.type(text)
    }

    private func copyTake(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showPanel(_ text: String, handsFree: Bool = false) {
        let screen = NSScreen.main?.frame ?? .zero
        let rect = NSRect(x: screen.midX - 84, y: screen.minY + 80, width: 168, height: 44)
        if let panel, let view = panel.contentView as? WaveformView {
            view.message = text == "Listening" ? nil : text
            view.handsFree = handsFree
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
        view.handsFree = handsFree
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func logMessage(_ message: String) {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        let logURL = logsDir.appendingPathComponent("rage-dictation.log")
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: data)
            return
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private func showError(_ title: String, detail: String) {
        cancelPendingPanel()
        panel?.orderOut(nil)
        lastErrorMessage = "\(title): \(detail)"
        logMessage("\(title): \(detail)")
        updateStatusButton()
        refreshMenu()
        guard !isShowingError else { return }
        isShowingError = true
        defer { isShowingError = false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}


final class WaveformView: NSView {
    var heights = Array(repeating: 2.0, count: 24) { didSet { needsDisplay = true } }
    var message: String? { didSet { needsDisplay = true } }
    var handsFree = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(calibratedWhite: 0.1, alpha: 0.88).setFill()
        pill.fill()
        if handsFree && message == nil {
            NSColor.systemGreen.withAlphaComponent(0.9).setStroke()
            pill.lineWidth = 1.5
            pill.stroke()
        }
        if let message {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
            let size = message.size(withAttributes: attributes)
            message.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            return
        }
        (handsFree ? NSColor.systemGreen : NSColor.white).setFill()
        for (index, height) in heights.enumerated() {
            let bar = NSRect(x: 13 + Double(index) * 6, y: (bounds.height - height) / 2, width: 3, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
