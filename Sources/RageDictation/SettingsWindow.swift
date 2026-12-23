import AppKit
import ApplicationServices
import AVFoundation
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
    static let onboardingSize = NSSize(width: 580, height: 540)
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
    @Published var setupStep = 1
    @Published var setupFocusToken = 0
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
    let selectEngine: (SpeechEngine) -> Void
    let selectTextInsertionMode: (TextInsertionMode) -> Void
    let setHotkey: (HotkeyBinding) -> Void
    let setRecordingHotkey: (Bool) -> Void
    let onActivateLicense: (String) -> Void
    let onDeactivateLicense: () -> Void
    let onBuyLicense: () -> Void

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
        onBuyLicense: @escaping () -> Void
    ) {
        self.stateDirectory = stateDirectory
        self.modelsDir = modelsDir
        self.defaults = defaults
        self.select = select
        self.download = download
        self.cancel = cancel
        self.delete = delete
        self.onPermissionsUpdated = onPermissionsUpdated
        self.selectEngine = selectEngine
        self.selectTextInsertionMode = selectTextInsertionMode
        self.setHotkey = setHotkey
        self.setRecordingHotkey = setRecordingHotkey
        self.onActivateLicense = onActivateLicense
        self.onDeactivateLicense = onDeactivateLicense
        self.onBuyLicense = onBuyLicense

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

    func show(tab: SettingsTab, setupStep: Int? = nil) {
        if let existingOnboarding = onboardingWindow {
            if tab == .setup || tab == .about {
                suppressOnboardingCompletionOnClose = true
            }
            existingOnboarding.close()
        }
        if tab == .setup {
            self.setupStep = setupStep ?? 1
        } else if let setupStep {
            self.setupStep = setupStep
        }
        selectedTab = tab
        if tab == .setup && self.setupStep == 3 {
            setupFocusToken &+= 1
        }
        if let window {
            activateAndPresent(window)
        }
    }

    func showOnboardingSheet() {
        setupStep = 1
        let window: NSWindow
        if let existing = onboardingWindow {
            window = existing
        } else {
            let created = NSWindow(
                contentRect: NSRect(origin: .zero, size: Layout.onboardingSize),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            created.title = "Welcome to Rage Dictation"
            created.contentMinSize = Layout.onboardingSize
            created.contentMaxSize = Layout.onboardingSize
            created.isReleasedWhenClosed = false
            created.collectionBehavior.insert(.moveToActiveSpace)
            created.delegate = self
            let hosting = NSHostingController(
                rootView: OnboardingFlowView(
                    controller: self,
                    isStandalone: true,
                    onDone: { [weak self] in self?.finishOnboarding() },
                    onOpenEngineSettings: { [weak self] tab in
                        self?.finishOnboarding()
                        self?.show(tab: tab)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
            hosting.sizingOptions = []
            created.contentViewController = hosting
            created.setContentSize(Layout.onboardingSize)
            created.center()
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
        if (notification.object as? NSWindow) === onboardingWindow {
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
            self.speechEngine = speechEngine
        }
        self.textInsertionMode = textInsertionMode
        self.licenseState = licenseState
        self.licenseFeedback = licenseFeedback
        refreshInputMethodStatus()
    }

    func refreshInputMethodStatus() {
        inputMethodStatus = InputMethodInstaller.status()
    }

    func installInputMethod() {
        inputMethodError = nil
        guard let binary = InputMethodInstaller.locateBinary() else {
            inputMethodError = InputMethodInstallerError.binaryNotFound.localizedDescription
            refreshInputMethodStatus()
            return
        }
        do {
            try InputMethodInstaller.installAndRegister(binaryURL: binary)
            _ = InputMethodInstaller.selectInputSource()
        } catch {
            inputMethodError = error.localizedDescription
        }
        refreshInputMethodStatus()
    }

    func selectInputMethodSource() {
        inputMethodError = nil
        if !InputMethodInstaller.selectInputSource() {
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
                    controller.setupStep = 1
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
                onDone: {
                    controller.defaults.set(true, forKey: "hasCompletedOnboarding")
                    savedConfirmation = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        savedConfirmation = false
                    }
                },
                onOpenEngineSettings: { controller.selectedTab = $0 },
                showSavedBadge: savedConfirmation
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
                                Button(imStatus.isInstalled ? "Reinstall & Register" : "Install & Register", action: controller.installInputMethod)
                                    .controlSize(.small)
                                if imStatus.isInstalled && !imStatus.isSelected {
                                    Button("Select Input Source", action: controller.selectInputMethodSource)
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

private struct OnboardingFlowView: View {
    @ObservedObject var controller: SettingsWindowController
    let isStandalone: Bool
    let onDone: () -> Void
    let onOpenEngineSettings: (SettingsTab) -> Void
    var showSavedBadge = false

    @State private var micStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var permissionTimer: Timer?
    @State private var scratchpadText = ""
    @State private var localFocusToken = 0

    private let steps: [(number: Int, title: String)] = [
        (1, "Welcome"),
        (2, "Permissions"),
        (3, "Try It"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            stepBar
            Divider()
            Group {
                switch controller.setupStep {
                case 1: welcomeStep
                case 2: permissionsStep
                default: tryItStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            Divider()
            footerBar
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
        }
        .onAppear {
            refreshPermissions()
            startPolling()
            if controller.setupStep == 3 { localFocusToken &+= 1 }
        }
        .onDisappear { stopPolling() }
        .onChange(of: controller.setupStep) { newStep in
            if newStep == 2 { refreshPermissions() }
            if newStep == 3 { localFocusToken &+= 1 }
        }
        .onChange(of: controller.setupFocusToken) { _ in
            if controller.setupStep == 3 { localFocusToken &+= 1 }
        }
    }

    private var stepBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.number) { index, item in
                let isActive = controller.setupStep == item.number
                let isCompleted = item.number < controller.setupStep
                Button {
                    controller.setupStep = item.number
                } label: {
                    HStack(spacing: 7) {
                        Text("\(item.number)")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .background(
                                Circle().fill(
                                    isActive
                                        ? Color.accentColor
                                        : (isCompleted ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.18))
                                )
                            )
                            .foregroundColor(
                                isActive ? .white : (isCompleted ? .accentColor : .secondary)
                            )
                        Text(item.title)
                            .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                            .foregroundColor(isActive ? .primary : .secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < steps.count - 1 {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor).opacity(0.8))
                        .frame(width: 34, height: 1)
                        .padding(.horizontal, 4)
                }
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
    }

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
                VStack(spacing: 3) {
                    Text("Welcome to Rage Dictation")
                        .font(.system(size: 20, weight: .semibold))
                    Text("Fast, private speech-to-text for macOS.")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.bottom, 16)

            InsetGroupContainer {
                featureRow(icon: "mic.fill", title: "Push-to-Talk", detail: "Hold \(controller.hotkeyBinding.displayName) to record, release to transcribe.")
                Divider().padding(.leading, 44)
                featureRow(icon: "waveform.circle.fill", title: "Hands-Free Double-Tap", detail: "Double-tap \(controller.hotkeyBinding.displayName) to keep dictating. Tap to stop.")
                Divider().padding(.leading, 44)
                featureRow(icon: "lock.shield.fill", title: "On-Device Transcription", detail: "Runs on your Mac with zero cloud uploads.")
                Divider().padding(.leading, 44)
                featureRow(icon: "text.cursor", title: "Types into Any App", detail: "Types directly wherever your cursor is.")
            }

            Spacer(minLength: 0)
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.accentColor)
                .frame(width: 20, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Grant Permissions")
                    .font(.system(size: 18, weight: .semibold))
                Text("Allow Microphone and Accessibility access so Rage Dictation can listen and type.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .padding(.top, 4)
            .padding(.bottom, 18)

            InsetGroupContainer {
                permissionRow(
                    title: "Microphone",
                    granted: micStatus == .authorized,
                    statusText: micStatus == .authorized ? "Allowed" : "Not allowed",
                    buttonTitle: "Allow Microphone",
                    action: requestMicrophone
                )
                Divider().padding(.leading, 44)
                permissionRow(
                    title: "Accessibility",
                    granted: accessibilityTrusted,
                    statusText: accessibilityTrusted ? "Allowed" : "Required to type",
                    buttonTitle: "Allow Accessibility",
                    action: requestAccessibility
                )
            }

            Text("Accessibility enables typing and suppresses macOS’s double-Command Dictation popup.")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .padding(.horizontal, 2)

            Spacer(minLength: 0)
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        statusText: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundColor(granted ? .green : .secondary)
                .frame(width: 20, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(statusText)
                    .font(.system(size: 11.5))
                    .foregroundColor(granted ? .green : .secondary)
            }
            Spacer(minLength: 8)
            if !granted {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private var tryItStep: some View {
        let usesWhisper = controller.speechEngine == .whisperCpp
        let missingMessage: String?
        if usesWhisper {
            let ready = controller.hasReadyLocalSetup()
            missingMessage = ready.hasModel && ready.hasExecutable
                ? nil : missingSetupMessage(hasModel: ready.hasModel, hasExecutable: ready.hasExecutable)
        } else {
            let status = controller.engineStatus
            missingMessage = status.isAvailable ? nil : status.summary
        }
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Try It Now")
                    .font(.system(size: 18, weight: .semibold))
                HStack(spacing: 5) {
                    Text("Hold or double-tap")
                    KeycapBadge(controller.hotkeyBinding.displayName)
                    Text("and speak — your dictation will type right here:")
                }
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            }
            .padding(.top, 2)

            ZStack(alignment: .topLeading) {
                AutofocusTextView(text: $scratchpadText, focusToken: localFocusToken)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Layout.groupCornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: Layout.groupCornerRadius)
                            .stroke(Color(nsColor: .separatorColor).opacity(Layout.borderOpacity), lineWidth: 1)
                    )
                if scratchpadText.isEmpty {
                    Text("Start speaking and watch words appear here…")
                        .font(.system(size: 14))
                        .foregroundColor(Color(nsColor: .placeholderTextColor))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 11)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 165, maxHeight: .infinity)

            if let missingMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                    Text(missingMessage)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(usesWhisper ? "Open Models" : "Open General") {
                        onOpenEngineSettings(usesWhisper ? .models : .general)
                    }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.orange.opacity(0.1))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.28), lineWidth: 1)
                )
            }
        }
    }

    private func missingSetupMessage(hasModel: Bool, hasExecutable: Bool) -> String {
        if !hasExecutable && !hasModel {
            return "whisper.cpp and a local model are missing."
        }
        if !hasExecutable {
            return "whisper-server / whisper-cli is missing. Install whisper.cpp."
        }
        return "No local Whisper model is downloaded yet."
    }

    private var footerBar: some View {
        HStack {
            if controller.setupStep > 1 {
                Button("Back") { controller.setupStep -= 1 }
            }
            Spacer()
            if controller.setupStep == 3 {
                if !isStandalone && showSavedBadge {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text("Saved").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(.trailing, 4)
                }
                Button("Clear") {
                    scratchpadText = ""
                    localFocusToken &+= 1
                }
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Next") { controller.setupStep += 1 }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func startPolling() {
        stopPolling()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { _ in
            refreshPermissions()
        }
    }

    private func stopPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    private func refreshPermissions() {
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let nowTrusted = AXIsProcessTrusted()
        if nowTrusted && !accessibilityTrusted {
            controller.onPermissionsUpdated()
        }
        accessibilityTrusted = nowTrusted
    }

    private func requestMicrophone() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { refreshPermissions() }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshPermissions()
        controller.onPermissionsUpdated()
    }
}

private struct AutofocusTextView: NSViewRepresentable {
    @Binding var text: String
    let focusToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        context.coordinator.textView = textView
        focusIfNeeded(textView: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        focusIfNeeded(textView: textView, coordinator: context.coordinator)
    }

    private func focusIfNeeded(textView: NSTextView, coordinator: Coordinator) {
        guard coordinator.lastFocusToken != focusToken else { return }
        coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async { [weak textView] in
            guard let textView, let window = textView.window else { return }
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            NSApp.activate(ignoringOtherApps: true)
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AutofocusTextView
        weak var textView: NSTextView?
        var lastFocusToken = -1

        init(parent: AutofocusTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}
