import AppKit
import Darwin
import DictationCore
import AudioToolbox
import CoreAudio
import Accelerate
import AVFoundation
import ApplicationServices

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
                fputs("Usage: RageDictation --transcribe audio.wav [--stream] [--model name] [--engine whisper|parakeet|speechanalyzer]\n", stderr)
                exit(2)
            }
            let engine: SpeechEngine
            if CommandLine.arguments.contains("--engine") {
                guard let raw = value("--engine"), let selected = SpeechEngine.parseCLI(raw) else {
                    fputs("Rage Dictation: --engine requires whisper, parakeet, or speechanalyzer\n", stderr)
                    exit(2)
                }
                engine = selected
            } else {
                engine = .default
            }
            let status = transcribeFile(URL(fileURLWithPath: CommandLine.arguments[2]),
                                        stream: engine.supportsStreaming && CommandLine.arguments.contains("--stream"),
                                        engine: engine)
            Transcriber.stopAllEngines()
            exit(status)
        }
        let initialOnboardingStep: OnboardingStep
        if CommandLine.arguments.contains("--onboarding"), CommandLine.arguments.contains("--onboarding-step") {
            guard let name = value("--onboarding-step"), let step = OnboardingStep(cliName: name) else {
                fputs("Rage Dictation: --onboarding-step requires intro, audio, keyboard, practice, or ready\n", stderr)
                exit(2)
            }
            initialOnboardingStep = step
        } else {
            initialOnboardingStep = .intro
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(initialOnboardingStep: initialOnboardingStep)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func transcribeFile(_ url: URL, stream: Bool, engine: SpeechEngine) -> Int32 {
        do {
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
                                               model: model, stateDirectory: stateDirectory, engine: engine).text
                }.filter { !$0.isEmpty }.joined(separator: " ")
                print(text)
            } else {
                print(try Transcriber.transcribe(samples: samples, sampleRate: Int(format.sampleRate),
                                                model: model, stateDirectory: stateDirectory, engine: engine).text)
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
        let explicitHost = value("--host")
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
        let initialHost = explicitHost ?? VMBridge.detectDefaultGateway()
        fputs("Rage Dictation VM receiver: connecting to \(initialHost):\(port)\n", stderr)
        let client = VMBridgeClient(host: explicitHost, port: port) { text in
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
    private let initialOnboardingStep: OnboardingStep

    init(initialOnboardingStep: OnboardingStep) {
        self.initialOnboardingStep = initialOnboardingStep
        super.init()
    }

    private let defaults: UserDefaults = {
        if let index = CommandLine.arguments.firstIndex(of: "--defaults-suite"), index + 1 < CommandLine.arguments.count,
           let suite = UserDefaults(suiteName: CommandLine.arguments[index + 1]) { return suite }
        return .standard
    }()
    private lazy var licenseManager = LicenseManager(defaults: defaults)
    private var licenseFeedback: LicenseFeedback?
    private var item: NSStatusItem!
    private let statusMenu = NSMenu()
    private var monitors: [Any] = []
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var eventTapUpgradeTimer: Timer?
    private var hotkeyReleaseTimer: Timer?
    private var imHotkeyObserver: NSObjectProtocol?
    private var hotkeyEnabled = false
    private var audioQueue: AudioQueueRef?
    private let callbackQueue = DispatchQueue(label: "rage-dictation.capture")
    private let streamQueue = DispatchQueue(label: "rage-dictation.transcription")
    private var takeOutput = TakeTextOutput(mode: nil, handsFree: false)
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
    private var captureWorkID: UInt64?
    private var takeHasVoice = false
    private var segmenter: Segmenter?
    private var speechStreamSession: SpeechAnalyzerStreamingSession?
    private var speechStreamStart: Task<Void, Never>?
    private var segmentError: String?
    private var panel: NSPanel?
    private var releasedAt: Date?
    private var isRecording = false
    private var isHandsFree = false
    private var activeTakeID: UInt64 = 0
    private var onboardingGate = OnboardingCaptureGate()
    private var onboardingCaptureSink: OnboardingCaptureSink?
    private var previewStop: DispatchWorkItem?
    private var hotkeyGeneration: UInt64 = 0
    private var hotkeyState = HotkeyStateMachine()
    private var hotkeyEvents = HotkeyEventDeduplicator()
    private lazy var hotkeyBinding = HotkeyBinding.load(from: defaults)
    private var isRecordingHotkey = false
    private var takeModel = ModelCatalog.defaultModelName
    private var takeStreaming = true
    private var takeEngine: SpeechEngine = .whisperCpp
    private var vmBridge: VMBridgeServer?
    private let downloader = ModelDownloader()
    private var modelMenuItems: [String: NSMenuItem] = [:]
    private var downloadError: String?
    private var settingsWindowController: SettingsWindowController?
    private var lastErrorMessage: String?
    private var isShowingError = false

    private var modelsDirectory: URL { stateDirectory.appendingPathComponent("models", isDirectory: true) }
    private var localModel: String {
        let name = ModelCatalog.resolveInitialLocalModel(savedName: defaults.string(forKey: "model.local"), modelsDir: modelsDirectory)
        return name.hasSuffix(".bin") ? String(name.dropLast(4)) : name
    }
    private var model: String { localModel }
    private var streaming: Bool { defaults.object(forKey: "streaming") as? Bool ?? true }

    private var copyToClipboard: Bool { defaults.bool(forKey: "copyToClipboard") }
    private var speechEngine: SpeechEngine { SpeechEngine.load(from: defaults) }
    private var textInsertionMode: TextInsertionMode { TextInsertionMode.load(from: defaults) }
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
        statusMenu.delegate = self
        populateMenu(statusMenu)
        item.menu = statusMenu
        if !CommandLine.arguments.contains("--no-hotkey") {
            installHotkey()
        }
        updateVMBridge()
        if CommandLine.arguments.contains("--onboarding") || !defaults.bool(forKey: "hasCompletedOnboarding") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                if self.licenseFeedback != nil,
                   self.settingsWindowController?.selectedTab == .about,
                   self.settingsWindowController?.window?.isVisible == true { return }
                self.showOnboarding()
            }
        }
    }

    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        if let key = urls.compactMap(LicenseManager.extractLicenseKey(from:)).first {
            activateLicense(key)
        } else {
            licenseFeedback = LicenseFeedback(message: "Invalid activation link.", isError: true)
            refreshModelControls()
        }
        showSettings(.about)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        downloader.cancel()
        vmBridge?.stop()
        vmBridge = nil
        stopHotkeyMonitoring()
        DispatchQueue.global(qos: .userInitiated).async {
            Transcriber.stopAllEngines()
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        let trialTitle: String?
        switch licenseManager.currentState() {
        case .unlicensedSourceBuild, .licensed:
            trialTitle = nil
        case .trialNotStarted(let trialDays):
            trialTitle = "Free Trial: \(trialDays) days — Activate License…"
        case .trialActive(let daysRemaining, _):
            trialTitle = "Trial: \(daysRemaining) day\(daysRemaining == 1 ? "" : "s") left — Activate License…"
        case .trialExpired:
            trialTitle = "Trial Expired — Activate License…"
        }
        if let trialTitle {
            let trialItem = NSMenuItem(title: trialTitle, action: #selector(openLicenseSettings), keyEquivalent: "")
            trialItem.target = self
            menu.addItem(trialItem)
            menu.addItem(.separator())
        }
        if textInsertionMode == .accessibility && !AXIsProcessTrusted() {
            menu.addItem(NSMenuItem(title: "⚠️ Grant Accessibility to Type — Open Settings", action: #selector(openAccessibilitySettings), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        if isHandsFree && onboardingGate.sessionID == nil {
            menu.addItem(NSMenuItem(title: "Stop Hands-Free Recording", action: #selector(stopHandsFreeFromMenu), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        if let lastErrorMessage {
            let errItem = NSMenuItem(title: "Last error: \(lastErrorMessage)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
            menu.addItem(.separator())
        }
        let engine = speechEngine
        if engine == .whisperCpp {
            menu.addItem(NSMenuItem(title: "Model", action: nil, keyEquivalent: ""))
            let selectedModel = model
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
        } else {
            let header = NSMenuItem(title: "Engine: \(engine.shortName)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
        }
        menu.addItem(NSMenuItem(title: "Last: \(defaults.string(forKey: "last") ?? "—")", action: nil, keyEquivalent: ""))
        let stream = NSMenuItem(title: "Streaming", action: engine.supportsStreaming ? #selector(toggleStreaming) : nil, keyEquivalent: "")
        stream.state = engine.supportsStreaming && streaming ? .on : .off
        stream.isEnabled = engine.supportsStreaming
        menu.addItem(stream)
        let clipboard = NSMenuItem(title: "Copy to Clipboard", action: #selector(toggleCopyToClipboard), keyEquivalent: "")
        clipboard.state = copyToClipboard ? .on : .off
        menu.addItem(clipboard)
        let loginStatus = LoginItemManager.mainApp.status()
        let loginTitle = loginStatus == .requiresApproval ? "Open at Login (Approve in Settings…)" : "Open at Login"
        let login = NSMenuItem(title: loginTitle, action: #selector(toggleLogin), keyEquivalent: "")
        login.state = loginStatus == .enabled ? .on : .off
        menu.addItem(login)
        if NSEvent.modifierFlags.contains(.option) || vmBridgeEnabled {
            let bridgeTitle: String
            if !vmBridgeEnabled {
                bridgeTitle = "VM Bridge (Tart)"
            } else if vmBridge?.isConnected == true {
                bridgeTitle = "VM Bridge (Tart) — Connected"
            } else {
                bridgeTitle = "VM Bridge (Tart) — Listening"
            }
            let bridgeItem = NSMenuItem(title: bridgeTitle, action: #selector(toggleVMBridge), keyEquivalent: "")
            bridgeItem.state = vmBridgeEnabled ? .on : .off
            menu.addItem(bridgeItem)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Rage Dictation", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        updateStatusButton()
    }

    @MainActor @objc private func openAccessibilitySettings() {
        AccessibilityPermission.request()
    }

    private func updateStatusButton() {
        guard let button = item?.button else { return }
        let showsHandsFree = isHandsFree && onboardingGate.sessionID == nil
        button.toolTip = showsHandsFree ? "Rage Dictation — Hands-Free Listening (tap \(hotkeyBinding.displayName) to stop)" : "Rage Dictation"
        button.contentTintColor = showsHandsFree ? NSColor.systemGreen : nil
    }

    @objc private func stopHandsFreeFromMenu() {
        guard onboardingGate.sessionID == nil else { return }
        resetHotkeyState()
        endRecording()
    }
    @objc private func toggleStreaming() { defaults.set(!streaming, forKey: "streaming"); refreshMenu() }

    @objc private func toggleCopyToClipboard() {
        defaults.set(!copyToClipboard, forKey: "copyToClipboard")
        refreshMenu()
    }

    @objc private func toggleVMBridge() {
        defaults.set(!vmBridgeEnabled, forKey: "vmBridgeEnabled")
        updateVMBridge()
        refreshMenu()
    }

    private func updateVMBridge() {
        if vmBridgeEnabled {
            if vmBridge == nil {
                let server = VMBridgeServer(host: nil, port: VMBridge.defaultPort) { [weak self] _ in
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

    @MainActor
    private func updateHotkeyBinding(_ binding: HotkeyBinding) {
        resetHotkeyState()
        endRecording()
        hotkeyBinding = binding
        binding.save(to: defaults)
        refreshModelControls()
    }

    @MainActor
    private func selectSpeechEngine(_ engine: SpeechEngine) {
        engine.save(to: defaults)
        if engine != .whisperCpp { Transcriber.stopLocalServer() }
        if engine != .parakeet { ParakeetEngine.unload() }
        refreshModelControls()
    }

    @MainActor
    private func selectTextInsertionMode(_ mode: TextInsertionMode) {
        mode.save(to: defaults)
        refreshModelControls()
    }

    @MainActor @objc private func openSettings() {
        showSettings(.setup)
    }

    @MainActor @objc private func openLicenseSettings() {
        showSettings(.about)
    }

    @MainActor
    private func activateLicense(_ key: String) {
        do {
            let payload = try licenseManager.activate(key: key)
            licenseFeedback = LicenseFeedback(message: "License activated for \(payload.email).", isError: false)
        } catch {
            licenseFeedback = LicenseFeedback(message: error.localizedDescription, isError: true)
        }
        refreshModelControls()
    }

    @MainActor
    private func deactivateLicense() {
        licenseManager.deactivate()
        licenseFeedback = nil
        refreshModelControls()
    }

    @MainActor
    private func buyLicense() {
        NSWorkspace.shared.open(URL(string: "https://ragedictation.com/checkout")!)
    }

    @MainActor
    private func ensureSettingsController() -> SettingsWindowController {
        if let existing = settingsWindowController { return existing }
        let controller = SettingsWindowController(
            stateDirectory: stateDirectory,
            modelsDir: modelsDirectory,
            defaults: defaults,
            select: { [weak self] in self?.selectLocalModel($0) },
            download: { [weak self] in self?.startModelDownload($0) },
            cancel: { [weak self] in self?.cancelModelDownload() },
            delete: { [weak self] in self?.deleteLocalModel($0) },
            onPermissionsUpdated: { [weak self] in self?.onPermissionsUpdated() },
            selectEngine: { [weak self] in self?.selectSpeechEngine($0) },
            selectTextInsertionMode: { [weak self] in self?.selectTextInsertionMode($0) },
            setHotkey: { [weak self] in self?.updateHotkeyBinding($0) },
            setRecordingHotkey: { [weak self] isRecording in
                guard let self else { return }
                self.isRecordingHotkey = isRecording
                if isRecording {
                    self.resetHotkeyState()
                    self.endRecording()
                }
            },
            onActivateLicense: { [weak self] in self?.activateLicense($0) },
            onDeactivateLicense: { [weak self] in self?.deactivateLicense() },
            onBuyLicense: { [weak self] in self?.buyLicense() },
            onboardingCapture: { [weak self] id, command, sink in
                self?.handleOnboardingCapture(id: id, command: command, sink: sink)
            },
            onLoginItemChanged: { [weak self] in self?.refreshMenu() }
        )
        settingsWindowController = controller
        return controller
    }

    @MainActor
    private func showSettings(_ tab: SettingsTab) {
        let controller = ensureSettingsController()
        refreshSettings()
        controller.show(tab: tab)
    }

    @MainActor
    private func showOnboarding() {
        let controller = ensureSettingsController()
        refreshSettings()
        controller.showOnboardingSheet(initialStep: initialOnboardingStep)
    }

    @MainActor
    private func refreshSettings() {
        settingsWindowController?.refresh(
            activeModelName: localModel,
            downloadingModelName: downloader.activeModelName,
            downloadProgress: downloader.activeProgress,
            downloadError: downloadError,
            hotkeyBinding: hotkeyBinding,
            speechEngine: speechEngine,
            textInsertionMode: textInsertionMode,
            licenseState: licenseManager.currentState(),
            licenseFeedback: licenseFeedback
        )
    }

    @MainActor
    private func refreshModelControls() {
        refreshMenu()
        refreshSettings()
    }

    @MainActor @objc private func selectModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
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
        let loginItem = LoginItemManager.mainApp
        do {
            try loginItem.toggle()
        } catch {
            let bundle = Bundle.main
            let detail = LoginItemManager.failureDetail(for: error, bundleURL: bundle.bundleURL,
                                                       bundleIdentifier: bundle.bundleIdentifier) {
                LoginItemManager.signingStatus(at: bundle.bundleURL)
            }
            showError("Login setting failed", detail: detail, openLoginItems: loginItem.openSettings)
        }
        refreshMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func onPermissionsUpdated() {
        refreshMenu()
        if hotkeyEnabled && eventTap == nil {
            if installEventTap() {
                stopFallbackMonitors()
                stopEventTapUpgradeTimer()
            }
        }
    }

    private func installHotkey() {
        hotkeyEnabled = true
        installIMHotkeyObserver()
        if installEventTap() {
            stopFallbackMonitors()
            stopEventTapUpgradeTimer()
            return
        }
        installFallbackMonitors()
        startEventTapUpgradeTimer()
    }

    private func installIMHotkeyObserver() {
        guard imHotkeyObserver == nil else { return }
        imHotkeyObserver = DistributedNotificationCenter.default().addObserver(
            forName: InputMethodHotkeyNotification.name,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleIMHotkeyNotification(notification)
        }
    }

    private func handleIMHotkeyNotification(_ notification: Notification) {
        guard onboardingGate.sessionID == nil, !isRecordingHotkey,
              let event = InputMethodHotkeyNotification.parse(notification.userInfo) else { return }
        let match = InputMethodHotkeyNotification.match(event, binding: hotkeyBinding)
        guard isPendingDesktopRelease(match) ||
              (eventTap == nil && acceptsCaptureHotkeys && !NSApp.isActive && !CGPreflightListenEventAccess()) else { return }
        let now = event.timestamp ?? ProcessInfo.processInfo.systemUptime
        let decision = decideHotkey(match, keyCode: event.keyCode, at: now,
                                    isPhysicalTime: event.timestamp != nil, consumePress: false)
        handleHotkeyAction(decision.action)
    }

    private func isPendingDesktopRelease(_ match: HotkeyEventMatch) -> Bool {
        match == .hotkeyUp && hotkeyState.isAwaitingRelease && onboardingGate.sessionID == nil && !isRecordingHotkey
    }

    private func decideHotkey(_ match: HotkeyEventMatch, keyCode: UInt16, at now: TimeInterval,
                              isPhysicalTime: Bool, consumePress: Bool) -> HotkeyDecision {
        guard match != .ignore, match != .hotkeyRepeat,
              hotkeyEvents.shouldHandle(match, keyCode: keyCode, at: now, isPhysicalTime: isPhysicalTime) else {
            return HotkeyDecision(action: .none, consumeEvent: false)
        }
        switch match {
        case .hotkeyDown:
            return hotkeyState.hotkeyDownDecision(at: now, consumePress: consumePress)
        case .hotkeyUp:
            return hotkeyState.hotkeyUpDecision(at: now)
        case .otherKeyOrModifier:
            return hotkeyState.otherKeyOrModifierPressedDecision(at: now)
        case .hotkeyRepeat, .ignore:
            return HotkeyDecision(action: .none, consumeEvent: false)
        }
    }

    private func installEventTap() -> Bool {
        if eventTap != nil { return true }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userInfo).takeUnretainedValue()
            return delegate.handleEventTap(type: type, event: event)
        }
        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        )
        guard let tap else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        eventTap = tap
        eventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handleEventTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        if isRecordingHotkey || !acceptsCaptureHotkeys || event.getIntegerValueField(.eventSourceUserData) == UnicodeTyper.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let match = hotkeyBinding.matchEvent(
            isFlagsChanged: type == .flagsChanged,
            isKeyDown: type == .keyDown,
            isKeyUp: type == .keyUp,
            isAutoRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            keyCode: keyCode,
            rawModifierFlags: event.flags.rawValue
        )
        if match == .hotkeyRepeat { return nil }
        let now = event.timestamp > 0 ? TimeInterval(event.timestamp) / 1_000_000_000.0 : ProcessInfo.processInfo.systemUptime
        let decision = decideHotkey(match, keyCode: keyCode, at: now,
                                    isPhysicalTime: event.timestamp > 0, consumePress: !hotkeyBinding.isModifierOnly)
        if decision.action != .none {
            let action = decision.action
            let generation = hotkeyGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hotkeyGeneration == generation else { return }
                self.handleHotkeyAction(action)
            }
        }
        return decision.consumeEvent ? nil : Unmanaged.passUnretained(event)
    }

    private func installFallbackMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleHotkey(event)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleHotkey(event)
            return event
        }) {
            monitors.append(local)
        }
        if hotkeyReleaseTimer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                self?.reconcileHotkeyRelease()
            }
            RunLoop.main.add(timer, forMode: .common)
            hotkeyReleaseTimer = timer
        }
    }

    private func stopFallbackMonitors() {
        hotkeyReleaseTimer?.invalidate()
        hotkeyReleaseTimer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func startEventTapUpgradeTimer() {
        stopEventTapUpgradeTimer()
        eventTapUpgradeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.hotkeyEnabled, self.eventTap == nil else { return }
            if self.installEventTap() {
                self.stopFallbackMonitors()
                self.stopEventTapUpgradeTimer()
                self.refreshMenu()
            }
        }
    }

    private func stopEventTapUpgradeTimer() {
        eventTapUpgradeTimer?.invalidate()
        eventTapUpgradeTimer = nil
    }

    private func handleHotkey(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != UnicodeTyper.syntheticEventTag else { return }
        let match = hotkeyBinding.matchEvent(
            isFlagsChanged: event.type == .flagsChanged,
            isKeyDown: event.type == .keyDown,
            isKeyUp: event.type == .keyUp,
            isAutoRepeat: event.type == .keyDown && event.isARepeat,
            keyCode: event.keyCode,
            rawModifierFlags: UInt64(event.modifierFlags.rawValue)
        )
        guard isPendingDesktopRelease(match) ||
              (eventTap == nil && !isRecordingHotkey && acceptsCaptureHotkeys) else { return }
        let now = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
        let decision = decideHotkey(match, keyCode: event.keyCode, at: now,
                                    isPhysicalTime: event.timestamp > 0, consumePress: !hotkeyBinding.isModifierOnly)
        handleHotkeyAction(decision.action)
    }

    private func reconcileHotkeyRelease() {
        guard hotkeyState.isHoldingPTT, onboardingGate.sessionID == nil, eventTap == nil, !isRecordingHotkey,
              case .preset(let preset) = hotkeyBinding else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard hotkeyState.shouldReconcileRelease(for: hotkeyBinding,
                                                 rawModifierFlags: UInt64(NSEvent.modifierFlags.rawValue), at: now) else { return }
        handleHotkeyAction(decideHotkey(.hotkeyUp, keyCode: preset.keyCode, at: now,
                                        isPhysicalTime: true, consumePress: false).action)
    }

    private func stopHotkeyMonitoring() {
        hotkeyEnabled = false
        stopEventTapUpgradeTimer()
        stopFallbackMonitors()
        if let observer = imHotkeyObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            imHotkeyObserver = nil
        }
        if let source = eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            eventTapSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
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

    private var acceptsCaptureHotkeys: Bool {
        guard onboardingGate.sessionID != nil else { return isRecording || !takeOutput.defersInsertion }
        return onboardingGate.mode == .practice && (onboardingGate.activeTakeID == nil || (isRecording && routesToOnboarding(activeTakeID)))
    }

    private func resetHotkeyState() {
        hotkeyState.reset()
        hotkeyEvents = HotkeyEventDeduplicator()
        hotkeyGeneration &+= 1
    }

    @MainActor
    func handleOnboardingCapture(id: UUID, command: OnboardingCaptureCommand, sink: OnboardingCaptureSink?) {
        switch command {
        case .startPreview, .armPractice:
            guard let sink else { return }
            if onboardingGate.sessionID != nil {
                let expectedGeneration = hotkeyGeneration &+ 1
                endOnboardingCapture(.cancelled, keepPracticeArmed: false)
                guard hotkeyGeneration == expectedGeneration else { return }
            } else {
                resetHotkeyState()
                let hadNormalCapture = isRecording || speechStreamSession != nil || panel?.isVisible == true
                discardTake()
                if hadNormalCapture {
                    panel?.orderOut(nil)
                    refreshMenu()
                }
            }
            guard licenseManager.canDictate else {
                sink(.failed("Your trial has expired. Activate a license to use dictation."))
                return
            }
            onboardingGate.arm(id: id, mode: command == .startPreview ? .preview : .practice)
            onboardingCaptureSink = sink
            if command == .startPreview { beginRecording() }
        case .cancel:
            guard onboardingGate.acceptsCommand(id: id, isCancel: true) else { return }
            endOnboardingCapture(.cancelled, keepPracticeArmed: false)
        case .press, .release, .finish:
            guard onboardingGate.acceptsCommand(id: id, isCancel: false), acceptsCaptureHotkeys else { return }
            let now = ProcessInfo.processInfo.systemUptime
            switch command {
            case .press:
                handleHotkeyAction(hotkeyState.hotkeyDownDecision(at: now, consumePress: false).action)
            case .release:
                handleHotkeyAction(hotkeyState.hotkeyUpDecision(at: now).action)
            default:
                resetHotkeyState()
                endRecording()
            }
        }
    }

    private func routesToOnboarding(_ takeID: UInt64) -> Bool {
        onboardingGate.outputRoute(activeTakeID: activeTakeID, takeID: takeID) == .localOnly
    }

    private func sendOnboardingEvent(_ event: OnboardingCaptureEvent, takeID: UInt64) {
        guard onboardingGate.acceptsEvent(activeTakeID: activeTakeID, eventTakeID: takeID),
              let sink = onboardingCaptureSink else { return }
        MainActor.assumeIsolated { sink(event) }
    }

    private func endOnboardingCapture(_ event: OnboardingCaptureEvent, keepPracticeArmed: Bool) {
        guard let sink = onboardingCaptureSink else { return }
        previewStop?.cancel()
        previewStop = nil
        if onboardingGate.activeTakeID != nil { discardTake() }
        onboardingGate.endTake(keepPracticeArmed: keepPracticeArmed)
        if onboardingGate.sessionID == nil {
            onboardingCaptureSink = nil
            resetHotkeyState()
        }
        MainActor.assumeIsolated { sink(event) }
    }

    private func beginRecording(handsFree: Bool = false) {
        guard !isRecording else { return }
        if onboardingGate.sessionID == nil && takeOutput.defersInsertion {
            resetHotkeyState()
            return
        }
        guard licenseManager.canDictate else {
            if onboardingGate.sessionID != nil {
                endOnboardingCapture(.failed("Your trial has expired. Activate a license to use dictation."), keepPracticeArmed: false)
            } else {
                resetHotkeyState()
                MainActor.assumeIsolated { showSettings(.about) }
            }
            return
        }
        let takeID = activeTakeID &+ 1
        if onboardingGate.sessionID != nil && !onboardingGate.beginTake(takeID: takeID) { return }
        activeTakeID = takeID
        if let previous = speechStreamSession {
            clearVolatileText()
            speechStreamSession = nil
            Task { await previous.cancel() }
        }
        segmentError = nil
        isRecording = true
        isHandsFree = handsFree
        let localMode = onboardingGate.sessionID != nil || (vmBridgeEnabled && isFrontmostTartVM()) ? nil : textInsertionMode
        takeOutput = TakeTextOutput(mode: localMode, handsFree: handsFree)
        takeModel = model
        takeEngine = speechEngine
        takeStreaming = takeEngine.supportsStreaming && (onboardingGate.mode == .preview || handsFree || streaming)
        captureLock.lock()
        captureWorkID = takeID
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        takeHasVoice = false
        captureLock.unlock()
        if onboardingGate.sessionID != nil {
            let engineStatus = Transcriber.engineStatus(for: takeEngine, stateDirectory: stateDirectory)
            if takeEngine == .whisperCpp && !ModelCatalog.isInstalled(name: takeModel, modelsDir: modelsDirectory) {
                failTake("Could not start dictation", detail: "Download a whisper.cpp model to use dictation.", takeID: takeID)
                return
            }
            guard engineStatus.isAvailable else {
                failTake("Could not start dictation", detail: engineStatus.summary, takeID: takeID)
                return
            }
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                break
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self, self.activeTakeID == takeID, self.isRecording else { return }
                        if granted {
                            self.startAudioQueue(takeID: takeID, handsFree: handsFree)
                        } else {
                            self.failTake("Could not start microphone", detail: "Allow microphone access in System Settings.", takeID: takeID)
                        }
                    }
                }
                return
            default:
                failTake("Could not start microphone", detail: "Allow microphone access in System Settings.", takeID: takeID)
                return
            }
        } else {
            lastErrorMessage = nil
            refreshMenu()
            showPanel("Listening", handsFree: handsFree)
        }
        startAudioQueue(takeID: takeID, handsFree: handsFree)
    }

    private func startAudioQueue(takeID: UInt64, handsFree: Bool) {
        let isOnboardingTake = routesToOnboarding(takeID)
        do {
            var format = AudioStreamBasicDescription(mSampleRate: defaultInputSampleRate(),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            captureSampleRate = Int(format.mSampleRate)
            waveNoiseFloor = -45
            waveSmoothedLevel = 0
            waveLastLevelTime = nil
            waveNextScroll = 0
            waveHeights = Array(repeating: 2, count: 24)
            let useLiveSpeechAnalyzer = (takeEngine == .speechAnalyzer && takeStreaming)
            let liveSession: SpeechAnalyzerStreamingSession?
            if useLiveSpeechAnalyzer {
                segmenter = nil
                let session = SpeechAnalyzerStreamingSession()
                speechStreamSession = session
                liveSession = session
                let sampleRate = Double(captureSampleRate)
                speechStreamStart = Task { @MainActor [weak self] in
                    guard self?.activeTakeID == takeID else { return }
                    do {
                        try await session.start(
                            sampleRate: sampleRate,
                            onVolatile: { [weak self] text in
                                DispatchQueue.main.async {
                                    guard let self, self.activeTakeID == takeID else { return }
                                    if self.routesToOnboarding(takeID) {
                                        self.sendOnboardingEvent(.volatile(text), takeID: takeID)
                                    } else {
                                        self.updateVolatileText(text)
                                    }
                                }
                            },
                            onFinal: { [weak self] piece in
                                DispatchQueue.main.async {
                                    self?.publishCommittedText(piece, takeID: takeID)
                                }
                            }
                        )
                    } catch {
                        self?.failTake("Transcription failed", detail: error.localizedDescription, takeID: takeID)
                    }
                }
            } else {
                speechStreamSession = nil
                liveSession = nil
                segmenter = Segmenter(sampleRate: captureSampleRate) { [weak self] start, end, _ in
                    self?.submitSegment(start: start, end: end, takeID: takeID)
                }
            }
            let streamingForTake = takeStreaming
            let status = AudioQueueNewInputWithDispatchQueue(&audioQueue, &format, 0, callbackQueue) { [weak self] queue, buffer, timestamp, _, _ in
                guard let self else { return }
                let frames = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
                guard frames > 0 else {
                    self.logAudioQueueStatus(AudioQueueEnqueueBuffer(queue, buffer, 0, nil), operation: "AudioQueueEnqueueBuffer")
                    return
                }
                let data = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
                var rms: Float = 0
                vDSP_rmsqv(data, 1, &rms, vDSP_Length(frames))
                let level = rms > 0 ? 20 * log10(Double(rms)) : -120
                let now = timestamp.pointee.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: timestamp.pointee.mHostTime) : ProcessInfo.processInfo.systemUptime
                self.captureLock.lock()
                guard self.captureWorkID == takeID else {
                    self.captureLock.unlock()
                    return
                }
                if let liveSession {
                    let chunk = Array(UnsafeBufferPointer(start: data, count: frames))
                    self.sampleBaseFrame += frames
                    liveSession.append(samples: chunk)
                } else {
                    self.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: frames))
                    let totalFrames = self.sampleBaseFrame + self.samples.count
                    self.segmenter?.feed(frame: totalFrames, level: level, now: now)
                    if streamingForTake {
                        let maxRetained = self.captureSampleRate * 15
                        if self.samples.count > maxRetained {
                            let drop = self.samples.count - maxRetained
                            self.samples.removeFirst(drop)
                            self.sampleBaseFrame += drop
                        }
                    }
                }
                let current = ProcessInfo.processInfo.systemUptime
                let elapsed = self.waveLastLevelTime.map { now - $0 } ?? 0
                self.waveLastLevelTime = now
                if level > -120 { self.waveNoiseFloor = min(level, self.waveNoiseFloor + elapsed, -22) }
                let gate = self.waveNoiseFloor + 6
                if level > max(-52, gate) { self.takeHasVoice = true }
                let target = pow(min(1, max(0, (level - gate) / (-15 - gate))), 2)
                self.waveSmoothedLevel = max(target, target + (self.waveSmoothedLevel - target) * exp(-elapsed / 0.09))
                self.waveHeights[23] = 2 + floor(24 * self.waveSmoothedLevel + 0.5)
                if current >= self.waveNextScroll {
                    self.waveNextScroll = current + 1 / 14
                    for index in 0..<23 { self.waveHeights[index] = self.waveHeights[index + 1] }
                    let heights = self.waveHeights
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeTakeID == takeID, self.isRecording else { return }
                        if isOnboardingTake {
                            self.sendOnboardingEvent(.waveform(heights.map { min(1, max(0, ($0 - 2) / 24)) }), takeID: takeID)
                        } else {
                            (self.panel?.contentView as? WaveformView)?.heights = heights
                        }
                    }
                }
                self.captureLock.unlock()
                self.logAudioQueueStatus(AudioQueueEnqueueBuffer(queue, buffer, 0, nil), operation: "AudioQueueEnqueueBuffer")
            }
            guard status == noErr, let queue = audioQueue else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            for _ in 0..<12 {
                var buffer: AudioQueueBufferRef?
                let allocated = AudioQueueAllocateBuffer(queue, 512 * format.mBytesPerFrame, &buffer)
                guard allocated == noErr, let buffer else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(allocated)) }
                let enqueued = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
                logAudioQueueStatus(enqueued, operation: "AudioQueueEnqueueBuffer")
                guard enqueued == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(enqueued)) }
            }
            let started = AudioQueueStart(queue, nil)
            guard started == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(started)) }
            if isOnboardingTake {
                if onboardingGate.mode == .preview {
                    let sessionID = onboardingGate.sessionID
                    let stop = DispatchWorkItem { [weak self] in
                        guard let self, self.onboardingGate.sessionID == sessionID,
                              self.onboardingGate.acceptsEvent(activeTakeID: self.activeTakeID, eventTakeID: takeID) else { return }
                        self.endRecording()
                    }
                    previewStop = stop
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.75, execute: stop)
                }
                sendOnboardingEvent(.listening(handsFree: handsFree), takeID: takeID)
            }
        } catch {
            if !isOnboardingTake {
                resetHotkeyState()
                cancelQuickTap()
                showError("Could not start microphone", detail: error.localizedDescription)
            } else {
                failTake("Could not start microphone", detail: error.localizedDescription, takeID: takeID)
            }
        }
    }

    private func logAudioQueueStatus(_ status: OSStatus, operation: String) {
        if status != noErr { NSLog("%@ failed with OSStatus %d", operation, status) }
    }

    private func cancelQuickTap() {
        guard isRecording else { return }
        if routesToOnboarding(activeTakeID) {
            endOnboardingCapture(.cancelled, keepPracticeArmed: true)
            return
        }
        discardTake()
        panel?.orderOut(nil)
        refreshMenu()
    }

    private func discardTake() {
        activeTakeID &+= 1
        clearVolatileText()
        _ = takeOutput.finish()
        speechStreamStart = nil
        isRecording = false
        isHandsFree = false
        captureLock.lock()
        captureWorkID = nil
        captureLock.unlock()
        if let audioQueue {
            logAudioQueueStatus(AudioQueueStop(audioQueue, true), operation: "AudioQueueStop")
            logAudioQueueStatus(AudioQueueDispose(audioQueue, true), operation: "AudioQueueDispose")
            self.audioQueue = nil
        }
        captureLock.lock()
        let liveSession = speechStreamSession
        speechStreamSession = nil
        segmenter = nil
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        captureLock.unlock()
        if let liveSession {
            Task { await liveSession.cancel() }
        }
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
        let takeID = activeTakeID
        let isOnboardingTake = routesToOnboarding(takeID)
        isRecording = false
        isHandsFree = false
        previewStop?.cancel()
        previewStop = nil
        releasedAt = Date()
        if let audioQueue {
            logAudioQueueStatus(AudioQueueFlush(audioQueue), operation: "AudioQueueFlush")
            logAudioQueueStatus(AudioQueueStop(audioQueue, true), operation: "AudioQueueStop")
            logAudioQueueStatus(AudioQueueDispose(audioQueue, true), operation: "AudioQueueDispose")
            self.audioQueue = nil
        }
        captureLock.lock()
        let liveSession = speechStreamSession
        let pendingStart = speechStreamStart
        speechStreamStart = nil
        let totalFrames = sampleBaseFrame + samples.count
        let shortOrSilent = isOnboardingTake && (!takeHasVoice || Double(totalFrames) / Double(captureSampleRate) < hotkeyState.maxTapDuration)
        if !shortOrSilent {
            segmenter?.flush(frame: totalFrames, now: ProcessInfo.processInfo.systemUptime)
        }
        let audio = takeStreaming ? [] : samples
        let rate = captureSampleRate
        let streamingEnabled = takeStreaming
        let modelForTake = takeModel
        let engineForTake = takeEngine
        segmenter = nil
        samples.removeAll(keepingCapacity: true)
        sampleBaseFrame = 0
        captureLock.unlock()
        if shortOrSilent {
            endOnboardingCapture(.finished(""), keepPracticeArmed: true)
            return
        }
        if !isOnboardingTake { refreshMenu() }
        guard totalFrames > 0 else {
            discardTake()
            panel?.orderOut(nil)
            return
        }
        if isOnboardingTake {
            sendOnboardingEvent(.transcribing, takeID: takeID)
            guard activeTakeID == takeID else { return }
        } else {
            showPanel("Transcribing…", handsFree: false)
        }
        if let liveSession {
            Task { @MainActor [weak self] in
                await pendingStart?.value
                guard self?.hasCaptureWork(takeID) == true else { return }
                do {
                    let wholeTake = try await liveSession.finish()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeTakeID == takeID else { return }
                        self.speechStreamSession = nil
                        let finalText = wholeTake.isEmpty ? self.takeOutput.transcript : wholeTake
                        if !isOnboardingTake { self.clearVolatileText() }
                        self.completeTake(finalText, takeID: takeID)
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeTakeID == takeID else { return }
                        self.failTake("Transcription failed", detail: error.localizedDescription, takeID: takeID)
                    }
                }
            }
        } else if streamingEnabled {
            streamQueue.async { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.activeTakeID == takeID else { return }
                    if let error = self.segmentError {
                        self.failTake("Transcription failed", detail: error, takeID: takeID)
                        return
                    }
                    self.completeTake(self.takeOutput.transcript, takeID: takeID)
                }
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self, self.hasCaptureWork(takeID) else { return }
                do {
                    let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, model: modelForTake, stateDirectory: stateDirectory, engine: engineForTake)
                    DispatchQueue.main.async {
                        guard self.activeTakeID == takeID else { return }
                        self.publishCommittedText(result.text, takeID: takeID)
                        self.completeTake(result.text, takeID: takeID, elapsed: result.elapsed)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.failTake("Transcription failed", detail: error.localizedDescription, takeID: takeID)
                    }
                }
            }
        }
    }

    private func publishCommittedText(_ piece: String, takeID: UInt64) {
        guard activeTakeID == takeID else { return }
        let insertion = takeOutput.append(piece)
        if routesToOnboarding(takeID) {
            if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sendOnboardingEvent(.committed(piece), takeID: takeID)
            }
        } else if let insertion {
            insertFinalText(insertion)
        }
    }

    private func completeTake(_ text: String, takeID: UInt64, elapsed: TimeInterval? = nil) {
        guard activeTakeID == takeID else { return }
        if routesToOnboarding(takeID) {
            let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if onboardingGate.shouldRecordTrialCompletion(takeID: takeID, transcript: transcript) {
                MainActor.assumeIsolated { recordCompletedTake(text: transcript) }
            }
            endOnboardingCapture(.finished(transcript), keepPracticeArmed: true)
            return
        }
        if let insertion = takeOutput.finish(finalText: text) { insertFinalText(insertion) }
        copyTake(text)
        MainActor.assumeIsolated { recordCompletedTake(text: text) }
        defaults.set(String(format: "%.1f s", elapsed ?? Date().timeIntervalSince(releasedAt ?? Date())), forKey: "last")
        panel?.orderOut(nil)
        refreshMenu()
    }

    private func failTake(_ title: String, detail: String, takeID: UInt64) {
        guard activeTakeID == takeID else { return }
        if routesToOnboarding(takeID) {
            endOnboardingCapture(.failed("\(title): \(detail)"), keepPracticeArmed: false)
        } else {
            if !isRecording, takeOutput.defersInsertion, let insertion = takeOutput.finish() {
                insertFinalText(insertion)
                copyTake(insertion)
            }
            resetHotkeyState()
            discardTake()
            showError(title, detail: detail)
        }
    }

    private func hasCaptureWork(_ takeID: UInt64) -> Bool {
        captureLock.lock()
        defer { captureLock.unlock() }
        return captureWorkID == takeID
    }

    @MainActor
    private func recordCompletedTake(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let previous = licenseManager.currentState()
        let updated = licenseManager.recordFirstSuccessfulDictationIfNeeded()
        if updated != previous {
            refreshModelControls()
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
        let modelForTake = takeModel
        let engineForTake = takeEngine
        streamQueue.async { [weak self] in
            guard let self, self.hasCaptureWork(takeID) else { return }
            do {
                let result = try Transcriber.transcribe(samples: audio, sampleRate: rate, model: modelForTake, stateDirectory: stateDirectory, engine: engineForTake)
                guard !result.text.isEmpty else { return }
                DispatchQueue.main.async {
                    guard self.activeTakeID == takeID else { return }
                    let prefix = self.takeOutput.transcript.isEmpty ? "" : " "
                    self.publishCommittedText(prefix + result.text, takeID: takeID)
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.activeTakeID == takeID else { return }
                    self.segmentError = error.localizedDescription
                }
            }
        }
    }

    private func isFrontmostTartVM() -> Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication
        return UnicodeTyper.isTartVM(
            bundleIdentifier: frontmost?.bundleIdentifier,
            localizedName: frontmost?.localizedName,
            executableName: frontmost?.executableURL?.lastPathComponent
        )
    }

    private func insertFinalText(_ text: String) {
        guard !text.isEmpty else { return }
        if vmBridgeEnabled && isFrontmostTartVM() {
            if vmBridge?.send(text) != true {
                logMessage("vm bridge send skipped: no Tart VM receiver connected")
            }
            return
        }
        if takeOutput.mode == .inputMethod {
            let command = InputMethodCommand.commit(text: text)
            var response = InputMethodIPC.send(command)
            if let failure = response, !failure.ok && !failure.activeClient {
                Thread.sleep(forTimeInterval: 0.05)
                response = InputMethodIPC.send(command)
            }
            if let response, response.ok && response.activeClient {
                return
            }
            if response != nil && AXIsProcessTrusted() {
                logMessage("IMK insert unavailable; falling back to Accessibility CGEvent typing")
                UnicodeTyper.type(text)
            } else {
                let detail = response?.error ?? "Could not confirm Keyboard Input Method insertion"
                if lastErrorMessage == nil { lastErrorMessage = detail }
                logMessage(detail)
                refreshMenu()
            }
            return
        }
        type(text)
    }

    private func updateVolatileText(_ text: String) {
        guard let command = takeOutput.volatileCommand(text),
              !(vmBridgeEnabled && isFrontmostTartVM()) else { return }
        _ = InputMethodIPC.send(command)
    }

    private func clearVolatileText() {
        updateVolatileText("")
    }

    private func type(_ text: String) {
        guard !text.isEmpty else { return }
        if !AXIsProcessTrusted() {
            let detail = "Accessibility permission is required to type into other apps."
            lastErrorMessage = detail
            logMessage(detail)
            refreshMenu()
            return
        }
        UnicodeTyper.type(text)
    }

    private func copyTake(_ text: String) {
        guard copyToClipboard, !text.isEmpty else { return }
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

    private func showError(_ title: String, detail: String, openLoginItems: (() -> Void)? = nil) {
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
        if let openLoginItems {
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Open Login Items Settings")
            if alert.runModal() == .alertSecondButtonReturn { openLoginItems() }
        } else {
            alert.runModal()
        }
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
