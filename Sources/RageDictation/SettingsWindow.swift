import AppKit
import DictationCore
import SwiftUI

enum SettingsTab: Hashable {
    case general
    case setup
    case models
    case about
}

struct LicenseFeedback: Equatable {
    let message: String
    let isError: Bool
}

private enum Layout {
    static let settingsSize = NSSize(width: 620, height: 600)
    static let settingsMinSize = NSSize(width: 580, height: 540)
    static let onboardingSize = NSSize(width: 856, height: 616)
    static let groupCornerRadius: CGFloat = 10
    static let borderOpacity: Double = 0.65
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, ObservableObject {
    @Published var activeModelName = ModelCatalog.defaultModelName
    @Published var downloadingModelName: String?
    @Published var downloadProgress = 0.0
    @Published var downloadError: String?
    @Published var selectedTab: SettingsTab = .general
    @Published var hotkeyBinding: HotkeyBinding = .default
    @Published var speechEngine: SpeechEngine = .default
    @Published var textInsertionMode: TextInsertionMode = .default
    @Published var licenseState: LicenseState = .unlicensedSourceBuild
    @Published var licenseFeedback: LicenseFeedback?
    @Published private(set) var inputMethodStatus: InputMethodStatus = InputMethodInstaller.status()
    @Published private(set) var inputMethodError: String?
    @Published private(set) var isPreparingEngine = false
    @Published private(set) var enginePrepareError: String?
    @Published private(set) var isRecordingShortcut = false
    @Published var setupStep: OnboardingStep = .intro
    @Published var showAccessibilityBackup: Bool = false
    @Published var setupFocusToken = 0
    @Published var passedAudioPreviewEngine: SpeechEngine? = nil
    @Published var passedAudioPreviewTranscript: String = ""
    @Published var updateResult: UpdateCheckResult?
    @Published var isCheckingForUpdates = false
    @Published var finderError: String?

    private var shortcutMonitor: Any?
    private var onboardingWindow: NSWindow?
    private var suppressOnboardingCompletionOnClose = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    }
    var versionDescription: String {
        "Version \(appVersion) (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))"
    }

    let stateDirectory: URL
    let modelsDir: URL
    let defaults: UserDefaults
    let select: (String) -> Void
    let download: (WhisperModel) -> Void
    let cancel: () -> Void
    let delete: (String) -> Void
    let onPermissionsUpdated: () -> Void
    private let selectEngineCallback: (SpeechEngine) -> Void
    let selectTextInsertionMode: (TextInsertionMode) -> Void
    let setHotkey: (HotkeyBinding) -> Void
    let setRecordingHotkey: (Bool) -> Void
    let onActivateLicense: (String) -> Void
    let onDeactivateLicense: () -> Void
    let onBuyLicense: () -> Void
    let onboardingCapture: OnboardingCaptureHandler

    init(
        stateDirectory: URL,
        modelsDir: URL,
        defaults: UserDefaults,
        select: @escaping (String) -> Void,
        download: @escaping (WhisperModel) -> Void,
        cancel: @escaping () -> Void,
        delete: @escaping (String) -> Void,
        onPermissionsUpdated: @escaping () -> Void,
        selectEngine: @escaping (SpeechEngine) -> Void,
        selectTextInsertionMode: @escaping (TextInsertionMode) -> Void,
        setHotkey: @escaping (HotkeyBinding) -> Void,
        setRecordingHotkey: @escaping (Bool) -> Void,
        onActivateLicense: @escaping (String) -> Void,
        onDeactivateLicense: @escaping () -> Void,
        onBuyLicense: @escaping () -> Void,
        onboardingCapture: @escaping OnboardingCaptureHandler
    ) {
        self.stateDirectory = stateDirectory
        self.modelsDir = modelsDir
        self.defaults = defaults
        self.select = select
        self.download = download
        self.cancel = cancel
        self.delete = delete
        self.onPermissionsUpdated = onPermissionsUpdated
        self.selectEngineCallback = selectEngine
        self.selectTextInsertionMode = selectTextInsertionMode
        self.setHotkey = setHotkey
        self.setRecordingHotkey = setRecordingHotkey
        self.onActivateLicense = onActivateLicense
        self.onDeactivateLicense = onDeactivateLicense
        self.onBuyLicense = onBuyLicense
        self.onboardingCapture = onboardingCapture

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Layout.settingsSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Rage Dictation"
        window.contentMinSize = Layout.settingsMinSize
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        super.init(window: window)
        window.delegate = self
        let hosting = NSHostingController(rootView: SettingsContentView(controller: self))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(Layout.settingsSize)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func activateAndPresent(_ targetWindow: NSWindow) {
        targetWindow.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.setActivationPolicy(.regular)
        targetWindow.orderFrontRegardless()
        let bringToFront: @MainActor @Sendable () -> Void = { [weak targetWindow] in
            guard let targetWindow else { return }
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            NSApp.activate(ignoringOtherApps: true)
            targetWindow.orderFrontRegardless()
            targetWindow.makeKeyAndOrderFront(nil)
        }
        DispatchQueue.main.async(execute: bringToFront)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: bringToFront)
    }

    private func restoreAccessoryPolicyIfNoWindowVisible() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !(self.window?.isVisible ?? false) && !(self.onboardingWindow?.isVisible ?? false) {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func show(tab: SettingsTab, setupStep: OnboardingStep? = nil, openAccessibilityBackup: Bool = false) {
        if let existingOnboarding = onboardingWindow {
            if tab == .setup || tab == .about {
                suppressOnboardingCompletionOnClose = true
            }
            existingOnboarding.close()
        }
        if tab == .setup {
            self.setupStep = setupStep ?? .intro
        } else if let setupStep {
            self.setupStep = setupStep
        }
        if openAccessibilityBackup {
            showAccessibilityBackup = true
        }
        selectedTab = tab
        if tab == .setup && self.setupStep == .practice {
            setupFocusToken &+= 1
        }
        if let window {
            activateAndPresent(window)
        }
    }

    func showOnboardingSheet() {
        setupStep = .intro
        let window: NSWindow
        if let existing = onboardingWindow {
            window = existing
        } else {
            let styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
            let visibleFrame = NSScreen.main?.visibleFrame
            let targetSize = Layout.onboardingSize
            let windowSize = NSSize(
                width: min(targetSize.width, visibleFrame?.width ?? targetSize.width),
                height: min(targetSize.height, visibleFrame?.height ?? targetSize.height)
            )
            let created = NSWindow(
                contentRect: NSRect(origin: .zero, size: windowSize),
                styleMask: styleMask,
                backing: .buffered,
                defer: false
            )
            created.title = "Rage Dictation"
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isMovableByWindowBackground = true
            let toolbar = NSToolbar(identifier: "OnboardingChrome")
            toolbar.showsBaselineSeparator = false
            created.toolbar = toolbar
            created.toolbarStyle = .unified
            created.contentMinSize = windowSize
            created.contentMaxSize = windowSize
            created.minSize = windowSize
            created.maxSize = windowSize
            created.isReleasedWhenClosed = false
            created.collectionBehavior.insert(.moveToActiveSpace)
            created.delegate = self
            let hosting = NSHostingController(
                rootView: OnboardingFlowView(
                    controller: self,
                    isStandalone: true,
                    onDone: { [weak self] in self?.finishOnboarding() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
            )
            hosting.sizingOptions = []
            created.contentViewController = hosting
            created.setContentSize(windowSize)
            created.makeFirstResponder(nil)
            if let visibleFrame {
                created.setFrameOrigin(NSPoint(
                    x: visibleFrame.midX - created.frame.width / 2,
                    y: visibleFrame.midY - created.frame.height / 2
                ))
            } else {
                created.center()
            }
            onboardingWindow = created
            window = created
        }
        activateAndPresent(window)
    }

    func finishOnboarding() {
        defaults.set(true, forKey: "hasCompletedOnboarding")
        onboardingWindow?.close()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecordingShortcut()
        let closingWindow = notification.object as? NSWindow
        if let closingWindow, closingWindow === onboardingWindow || closingWindow === window {
            onboardingCapture(OnboardingCaptureGate.cancelAllID, .cancel, nil)
        }
        if closingWindow === onboardingWindow {
            if suppressOnboardingCompletionOnClose {
                suppressOnboardingCompletionOnClose = false
            } else {
                defaults.set(true, forKey: "hasCompletedOnboarding")
            }
            onboardingWindow?.contentViewController = nil
            onboardingWindow = nil
        }
        restoreAccessoryPolicyIfNoWindowVisible()
    }

    func refresh(
        activeModelName: String,
        downloadingModelName: String?,
        downloadProgress: Double,
        downloadError: String?,
        hotkeyBinding: HotkeyBinding,
        speechEngine: SpeechEngine,
        textInsertionMode: TextInsertionMode,
        licenseState: LicenseState,
        licenseFeedback: LicenseFeedback?
    ) {
        self.activeModelName = activeModelName
        self.downloadingModelName = downloadingModelName
        self.downloadProgress = downloadProgress
        self.downloadError = downloadError
        self.hotkeyBinding = hotkeyBinding
        if self.speechEngine != speechEngine {
            enginePrepareError = nil
            passedAudioPreviewEngine = nil
            passedAudioPreviewTranscript = ""
            self.speechEngine = speechEngine
        }
        self.textInsertionMode = textInsertionMode
        self.licenseState = licenseState
        self.licenseFeedback = licenseFeedback
        refreshInputMethodStatus()
    }

    func selectEngine(_ engine: SpeechEngine) {
        if engine != speechEngine {
            passedAudioPreviewEngine = nil
            passedAudioPreviewTranscript = ""
        }
        selectEngineCallback(engine)
    }

    func refreshInputMethodStatus() {
        inputMethodStatus = InputMethodInstaller.status()
    }

    func installInputMethod(selectAfterInstall: Bool = true) {
        inputMethodError = nil
        guard let binary = InputMethodInstaller.locateBinary() else {
            inputMethodError = InputMethodInstallerError.binaryNotFound.localizedDescription
            refreshInputMethodStatus()
            return
        }
        do {
            try InputMethodInstaller.installAndRegister(binaryURL: binary)
            if selectAfterInstall {
                _ = InputMethodInstaller.selectInputSource()
            }
        } catch {
            inputMethodError = error.localizedDescription
        }
        refreshInputMethodStatus()
    }

    func registerInputMethod() {
        inputMethodError = nil
        do {
            try InputMethodInstaller.registerInputSource()
        } catch {
            inputMethodError = error.localizedDescription
        }
        refreshInputMethodStatus()
    }

    func selectInputMethodSource(openSettingsOnFailure: Bool = true) {
        inputMethodError = nil
        if !InputMethodInstaller.selectInputSource() && openSettingsOnFailure {
            openKeyboardInputSourcesSettings()
        }
        refreshInputMethodStatus()
    }

    func openKeyboardInputSourcesSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    var engineStatus: EngineStatus {
        Transcriber.engineStatus(for: speechEngine, stateDirectory: stateDirectory)
    }

    var isEnginePreferencePristine: Bool {
        defaults.object(forKey: SpeechEngine.defaultsKey) == nil
    }

    var isSelectedWhisperModelReady: Bool {
        ModelCatalog.isInstalled(name: activeModelName, modelsDir: modelsDir)
            && Transcriber.hasLocalExecutable(stateDirectory: stateDirectory)
    }

    func prepareSelectedEngine() {
        guard !isPreparingEngine else { return }
        isPreparingEngine = true
        enginePrepareError = nil
        Transcriber.prepareEngine(speechEngine, model: activeModelName, stateDirectory: stateDirectory) { [weak self] result in
            DispatchQueue.main.async {
                self?.isPreparingEngine = false
                if case .failure(let error) = result {
                    self?.enginePrepareError = error.localizedDescription
                }
            }
        }
    }

    func startRecordingShortcut() {
        guard shortcutMonitor == nil else { return }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.window === self.window,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != UnicodeTyper.syntheticEventTag else {
                return event
            }
            guard !event.isARepeat else { return nil }
            let modifiers = HotkeyModifiers.fromRawModifierFlags(UInt64(event.modifierFlags.rawValue))
            if event.keyCode != 53 || !modifiers.isEmpty {
                self.setHotkey(.custom(keyCode: event.keyCode, modifiers: modifiers))
            }
            self.stopRecordingShortcut()
            return nil
        }
        guard shortcutMonitor != nil else { return }
        isRecordingShortcut = true
        setRecordingHotkey(true)
    }

    func stopRecordingShortcut() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        isRecordingShortcut = false
        setRecordingHotkey(false)
    }

    func hasReadyLocalSetup() -> (hasModel: Bool, hasExecutable: Bool) {
        let hasModel = ModelCatalog.availableLocalModels(modelsDir: modelsDir)
            .contains { ModelCatalog.isInstalled(name: $0.name, modelsDir: modelsDir) }
        let hasExecutable = Transcriber.hasLocalExecutable(stateDirectory: stateDirectory)
        return (hasModel, hasExecutable)
    }

    func checkForUpdates() {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        updateResult = nil
        UpdateChecker.checkForUpdates(currentVersion: appVersion) { [weak self] result in
            self?.isCheckingForUpdates = false
            self?.updateResult = result
        }
    }
}

private struct KeycapBadge: View {
    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }
}

private struct InsetGroupContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(
            RoundedRectangle(cornerRadius: Layout.groupCornerRadius)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .clipShape(RoundedRectangle(cornerRadius: Layout.groupCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.groupCornerRadius)
                .stroke(Color(nsColor: .separatorColor).opacity(Layout.borderOpacity), lineWidth: 1)
        )
    }
}

private struct SettingsContentView: View {
    @ObservedObject var controller: SettingsWindowController
    @State private var modelToDelete: WhisperModel?
    @State private var savedConfirmation = false
    @State private var licenseKey = ""

    private var tabSelection: Binding<SettingsTab> {
        Binding(
            get: { controller.selectedTab },
            set: { newTab in
                if newTab == .setup && controller.selectedTab != .setup {
                    controller.setupStep = .intro
                }
                controller.selectedTab = newTab
            }
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            trialBanner
            settingsTabs
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: controller.licenseState) { _, state in
            if case .licensed = state { licenseKey = "" }
        }
        .alert("Delete downloaded model?", isPresented: Binding(
            get: { modelToDelete != nil },
            set: { if !$0 { modelToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { modelToDelete = nil }
            Button("Delete", role: .destructive) {
                if let modelToDelete { controller.delete(modelToDelete.name) }
                modelToDelete = nil
            }
        } message: {
            Text("\(modelToDelete?.displayName ?? "This model") will be removed from this Mac.")
        }
    }

    private var settingsTabs: some View {
        TabView(selection: tabSelection) {
            generalTab
                .tabItem { Text("General") }
                .tag(SettingsTab.general)

            OnboardingFlowView(
                controller: controller,
                isStandalone: false,
                showSavedBadge: savedConfirmation,
                onDone: {
                    controller.defaults.set(true, forKey: "hasCompletedOnboarding")
                    savedConfirmation = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        savedConfirmation = false
                    }
                }
            )
            .tabItem { Text("Setup") }
            .tag(SettingsTab.setup)

            modelsTab
                .tabItem { Text("Models") }
                .tag(SettingsTab.models)

            aboutTab
                .tabItem { Text("About") }
                .tag(SettingsTab.about)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trialBannerMessage: String? {
        switch controller.licenseState {
        case .trialActive(let daysRemaining, _):
            return "Free trial · \(daysRemaining) day\(daysRemaining == 1 ? "" : "s") left"
        case .trialExpired:
            return "Dictation is paused because your trial expired."
        default:
            return nil
        }
    }

    @ViewBuilder
    private var trialBanner: some View {
        if let message = trialBannerMessage {
            InsetGroupContainer {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 8)
                    Button("Activate") { controller.selectedTab = .about }
                    Button("Buy License — $30", action: controller.onBuyLicense)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private var generalTab: some View {
        let status = controller.engineStatus
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("General")
                        .font(.system(size: 18, weight: .semibold))
                    Text("Choose how to start and transcribe dictation.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }

                InsetGroupContainer {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Dictation Hotkey").font(.headline)
                            Spacer()
                            KeycapBadge(controller.hotkeyBinding.displayName)
                            if !controller.hotkeyBinding.isDefault {
                                Button("Reset") { controller.setHotkey(.default) }
                                    .disabled(controller.isRecordingShortcut)
                            }
                        }
                        Picker("Preset Key", selection: Binding(
                            get: { controller.hotkeyBinding },
                            set: { controller.setHotkey($0) }
                        )) {
                            ForEach(HotkeyPreset.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(HotkeyBinding.preset(preset))
                            }
                            if !controller.hotkeyBinding.isModifierOnly {
                                Text("Custom").tag(controller.hotkeyBinding)
                            }
                        }
                        .disabled(controller.isRecordingShortcut)
                        Button(controller.isRecordingShortcut ? "Press a key… (Esc to cancel)" : "Record Shortcut…") {
                            if controller.isRecordingShortcut {
                                controller.stopRecordingShortcut()
                            } else {
                                controller.startRecordingShortcut()
                            }
                        }
                        Text("Hold to talk, or double-tap for hands-free dictation.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                }

                InsetGroupContainer {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Speech Engine").font(.headline)
                        Picker("Engine", selection: Binding(
                            get: { controller.speechEngine },
                            set: { controller.selectEngine($0) }
                        )) {
                            ForEach(SpeechEngine.allCases, id: \.self) { engine in
                                Text(engine.displayName).tag(engine)
                            }
                        }
                        .disabled(controller.isPreparingEngine)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(status.isReady ? Color.green : status.isAvailable ? Color.orange : Color.secondary)
                                .frame(width: 7, height: 7)
                            Text(status.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if controller.isPreparingEngine {
                                ProgressView().controlSize(.small)
                            } else if controller.speechEngine == .whisperCpp {
                                Button("Manage Models") { controller.selectedTab = .models }
                            } else if status.isAvailable && (!status.isReady || controller.speechEngine == .speechAnalyzer) {
                                Button("Download / Prepare", action: controller.prepareSelectedEngine)
                            }
                        }
                        if let error = controller.enginePrepareError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(14)
                }

                InsetGroupContainer {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Text Insertion").font(.headline)
                        Picker("Method", selection: Binding(
                            get: { controller.textInsertionMode },
                            set: { controller.selectTextInsertionMode($0) }
                        )) {
                            ForEach(TextInsertionMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        if controller.textInsertionMode == .inputMethod {
                            let imStatus = controller.inputMethodStatus
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(imStatus.hasActiveClient ? Color.green : imStatus.isInstalled ? Color.orange : Color.secondary)
                                    .frame(width: 7, height: 7)
                                Text(imStatus.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Refresh", action: controller.refreshInputMethodStatus)
                                    .controlSize(.small)
                            }
                            HStack(spacing: 8) {
                                Button(imStatus.isInstalled ? "Reinstall & Register" : "Install & Register") {
                                    controller.installInputMethod()
                                }
                                .controlSize(.small)
                                if imStatus.isEnabled && !imStatus.isSelected {
                                    Button("Select Input Source") { controller.selectInputMethodSource() }
                                        .controlSize(.small)
                                }
                                Button("Open Keyboard Settings", action: controller.openKeyboardInputSourcesSettings)
                                    .controlSize(.small)
                            }
                            if let imError = controller.inputMethodError {
                                Text(imError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            Text("Typing and Right ⌘ (while in a text field) work with zero Accessibility once \"Rage Dictation\" is added in System Settings → Keyboard → Input Sources → Edit → + → English. macOS caches Input Methods per login session, so log out and back in once after first install if it doesn't appear yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Types directly into any app via CGEvent (requires Accessibility permission).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .onDisappear { controller.stopRecordingShortcut() }
    }

    private var modelsTab: some View {
        let models = ModelCatalog.availableLocalModels(modelsDir: controller.modelsDir)
        let displayPath = (controller.modelsDir.path as NSString).abbreviatingWithTildeInPath

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Whisper Models")
                    .font(.system(size: 18, weight: .semibold))
                Text("Transcription runs locally on your Mac. Download or switch models anytime.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ScrollView {
                InsetGroupContainer {
                    LazyVStack(spacing: 0) {
                        ForEach(models, id: \.name) { model in
                            modelRow(model)
                            if model.name != models.last?.name {
                                Divider().padding(.leading, 14)
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }

            if let downloadError = controller.downloadError {
                Text(downloadError)
                    .font(.caption)
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Text(displayPath)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Reveal in Finder") {
                        do {
                            try FileManager.default.createDirectory(at: controller.modelsDir, withIntermediateDirectories: true)
                            controller.finderError = nil
                            NSWorkspace.shared.open(controller.modelsDir)
                        } catch {
                            controller.finderError = error.localizedDescription
                        }
                    }
                    .controlSize(.small)
                }
                if let finderError = controller.finderError {
                    Text(finderError)
                        .font(.caption)
                        .foregroundColor(.red)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func modelRow(_ model: WhisperModel) -> some View {
        let installed = ModelCatalog.isInstalled(name: model.name, modelsDir: controller.modelsDir)
        let activeDownload = controller.downloadingModelName == model.name
        let size = ModelCatalog.fileSizeBytes(forModelNamed: model.name, in: controller.modelsDir)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                        .font(.system(size: 13, weight: .medium))
                    if installed && controller.activeModelName == model.name {
                        Text("Active")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.accentColor.opacity(0.14))
                            )
                    }
                }
                Text(model.summary)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if activeDownload {
                HStack(spacing: 8) {
                    ProgressView(value: controller.downloadProgress)
                        .frame(width: 72)
                    Text(model.sizeLabel)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    Button("Cancel", action: controller.cancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            } else if installed {
                HStack(spacing: 8) {
                    Text(size.map(ModelCatalog.formattedByteCount) ?? model.sizeLabel)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    if controller.activeModelName != model.name {
                        Button("Select") { controller.select(model.name) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Button {
                        modelToDelete = model
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                    .help("Delete downloaded model")
                    .accessibilityLabel("Delete \(model.displayName)")
                }
            } else {
                HStack(spacing: 8) {
                    Text(model.sizeLabel)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    Button("Download") { controller.download(model) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(controller.downloadingModelName != nil)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }

    private var aboutTab: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 76, height: 76)

                VStack(spacing: 3) {
                    Text("Rage Dictation")
                        .font(.system(size: 22, weight: .semibold))
                    Text(controller.versionDescription)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }

                Text("Fast, private speech-to-text for macOS.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .padding(.top, 2)

                HStack(spacing: 6) {
                    Text("Patrick Gallagher")
                        .foregroundColor(.secondary)
                    Text("·")
                        .foregroundColor(.secondary.opacity(0.6))
                    Link("GitHub", destination: URL(string: "https://github.com/pi0neerpat/rage-dictation")!)
                }
                .font(.system(size: 12))
                .padding(.top, 2)

                Divider()
                    .frame(width: 240)
                    .padding(.vertical, 10)

                VStack(spacing: 10) {
                    Button("Check for Updates", action: controller.checkForUpdates)
                        .disabled(controller.isCheckingForUpdates)

                    updateStatus
                        .frame(minHeight: 44, alignment: .top)
                }

                licenseCard
                    .multilineTextAlignment(.leading)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
    }

    private var licenseCard: some View {
        InsetGroupContainer {
            VStack(alignment: .leading, spacing: 8) {
                Text("License")
                    .font(.system(size: 13, weight: .semibold))
                Text(licenseStatus)
                    .foregroundStyle(.secondary)

                switch controller.licenseState {
                case .unlicensedSourceBuild:
                    EmptyView()
                case .licensed:
                    Button("Deactivate", action: controller.onDeactivateLicense)
                case .trialNotStarted, .trialActive, .trialExpired:
                    let trimmedKey = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    HStack(spacing: 8) {
                        TextField("License key", text: $licenseKey)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                if !trimmedKey.isEmpty { controller.onActivateLicense(trimmedKey) }
                            }
                        Button("Activate") { controller.onActivateLicense(trimmedKey) }
                            .buttonStyle(.borderedProminent)
                            .disabled(trimmedKey.isEmpty)
                    }
                    Button("Buy License — $30", action: controller.onBuyLicense)
                }

                if let feedback = controller.licenseFeedback {
                    Text(feedback.message)
                        .foregroundStyle(feedback.isError ? Color.red : Color.green)
                }
            }
            .font(.system(size: 12))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    private var licenseStatus: String {
        switch controller.licenseState {
        case .unlicensedSourceBuild:
            return "Source build — licensing is disabled."
        case .licensed(let payload):
            return "Licensed to \(payload.email) (\(payload.tier))"
        case .trialNotStarted(let trialDays):
            return "Your \(trialDays)-day free trial starts with your first successful dictation."
        case .trialActive(let daysRemaining, let expiresAt):
            return "\(daysRemaining) day\(daysRemaining == 1 ? "" : "s") left · Expires \(expiresAt.formatted(date: .abbreviated, time: .omitted))"
        case .trialExpired(let expiredAt):
            return "Trial expired on \(expiredAt.formatted(date: .abbreviated, time: .omitted)). Activate a license to resume dictation."
        }
    }

    @ViewBuilder
    private var updateStatus: some View {
        if controller.isCheckingForUpdates {
            Text("Checking for updates…")
                .font(.caption)
                .foregroundColor(.secondary)
        } else if let result = controller.updateResult {
            switch result {
            case .upToDate(let current):
                Text("You’re up to date (v\(current)).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            case .updateAvailable(let latest, let releaseURL, let dmgURL, _):
                VStack(spacing: 6) {
                    Text("Version \(latest) is available.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("Download Update") {
                        NSWorkspace.shared.open(dmgURL ?? releaseURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            case .noReleasesYet:
                Text("No releases published yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            case .failed(let message):
                Text("Couldn’t check for updates: \(message)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: 360)
            }
        } else {
            Color.clear.frame(height: 1)
        }
    }
}
