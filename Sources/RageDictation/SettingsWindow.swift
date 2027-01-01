import AppKit
import DictationCore
import ServiceManagement
import SwiftUI

enum SettingsTab: String, CaseIterable, Hashable {
    case setup
    case models
    case about

    var title: String {
        switch self {
        case .setup: return "Setup"
        case .models: return "Models"
        case .about: return "About"
        }
    }

    var symbolName: String {
        switch self {
        case .setup: return "slider.horizontal.3"
        case .models: return "arrow.down.circle"
        case .about: return "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("settings.\(rawValue)")
    }
}

extension SpeechEngine {
    var usesLocalModels: Bool { self == .whisperCpp || self == .parakeet }
}

struct LicenseFeedback: Equatable {
    let message: String
    let isError: Bool
}

private enum Layout {
    static let groupCornerRadius: CGFloat = 10
    static let borderOpacity: Double = 0.65
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, ObservableObject {
    @Published var activeModelName = ModelCatalog.defaultModelName
    @Published var downloadingModelName: String?
    @Published var downloadProgress = 0.0
    @Published var downloadError: String?
    @Published var selectedTab: SettingsTab = .setup {
        didSet { syncToolbarSelection() }
    }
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
    @Published var setupFocusToken = 0
    @Published var passedAudioPreviewEngine: SpeechEngine? = nil
    @Published var passedAudioPreviewTranscript: String = ""
    @Published var updateResult: UpdateCheckResult?
    @Published var isCheckingForUpdates = false
    @Published var finderError: String?
    @Published private(set) var loginItemStatus: SMAppService.Status
    @Published private(set) var loginItemError: String?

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
    private let loginItemManager: LoginItemManager
    private let onLoginItemChanged: () -> Void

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
        onboardingCapture: @escaping OnboardingCaptureHandler,
        loginItemManager: LoginItemManager = .mainApp,
        onLoginItemChanged: @escaping () -> Void = {}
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
        self.loginItemManager = loginItemManager
        self.onLoginItemChanged = onLoginItemChanged
        self.loginItemStatus = loginItemManager.status()

        let window = SetupWindow(
            contentRect: NSRect(origin: .zero, size: SetupLayout.settingsMinSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .visible
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "Settings")
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.showsBaselineSeparator = true
        toolbar.delegate = self
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        window.titlebarSeparatorStyle = .line
        syncToolbarSelection()

        window.host(SettingsContentView(controller: self), minimumContentSize: SetupLayout.settingsMinSize)
        window.center()
    }

    func syncLoginItemStatus() {
        let status = loginItemManager.status()
        guard status != loginItemStatus else { return }
        loginItemError = nil
        loginItemStatus = status
        onLoginItemChanged()
    }

    func setLoginItemEnabled(_ enabled: Bool, openSettingsOnApproval: Bool = true) {
        do {
            loginItemStatus = try loginItemManager.setEnabled(enabled, openSettingsOnApproval: openSettingsOnApproval)
            loginItemError = nil
        } catch {
            loginItemStatus = loginItemManager.status()
            loginItemError = "Couldn’t update the login setting ·"
        }
        onLoginItemChanged()
    }

    func openLoginItemsSettings() {
        loginItemManager.openSettings()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func syncToolbarSelection() {
        window?.title = selectedTab.title
        window?.toolbar?.selectedItemIdentifier = selectedTab.toolbarIdentifier
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == itemIdentifier }) else {
            return nil
        }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(selectToolbarTab(_:))
        return item
    }

    @objc private func selectToolbarTab(_ item: NSToolbarItem) {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == item.itemIdentifier }) else {
            return
        }
        if tab == .setup {
            setupStep = .intro
        }
        selectedTab = tab
    }

    func openSetup(step: OnboardingStep) {
        setupStep = step
        selectedTab = .setup
        if let window, !window.isKeyWindow {
            activateAndPresent(window)
        }
    }

    private func activateAndPresent(_ targetWindow: NSWindow) {
        targetWindow.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.setActivationPolicy(.regular)
        targetWindow.orderFrontRegardless()
        let bringToFront: @MainActor @Sendable () -> Void = { [weak targetWindow] in
            guard let targetWindow, targetWindow.isVisible else { return }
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

    func show(tab: SettingsTab) {
        if let existingOnboarding = onboardingWindow {
            if tab == .setup || tab == .about {
                suppressOnboardingCompletionOnClose = true
            }
            existingOnboarding.close()
        }
        if tab == .setup {
            setupStep = .intro
        }
        selectedTab = tab
        if let window {
            activateAndPresent(window)
        }
    }

    func showOnboardingSheet(initialStep: OnboardingStep = .intro) {
        setupStep = initialStep
        let window: NSWindow
        if let existing = onboardingWindow {
            window = existing
        } else {
            let styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
            let visibleFrame = NSScreen.main?.visibleFrame
            let windowSize = SetupLayout.onboardingSize
            let created = SetupWindow(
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
            created.isReleasedWhenClosed = false
            created.collectionBehavior.insert(.moveToActiveSpace)
            created.delegate = self
            created.host(
                OnboardingFlowView(
                    controller: self,
                    isStandalone: true,
                    onDone: { [weak self] in self?.finishOnboarding() }
                )
                .frame(minWidth: windowSize.width, maxWidth: .infinity,
                       minHeight: windowSize.height, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top),
                minimumContentSize: windowSize
            )
            created.contentMaxSize = windowSize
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
        let status = InputMethodInstaller.status()
        if status != inputMethodStatus {
            inputMethodStatus = status
        }
    }

    func installInputMethod(selectAfterInstall: Bool = true) {
        inputMethodError = nil
        do {
            try InputMethodInstaller.installAndRegister()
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

    @discardableResult
    func selectInputMethodSource(openSettingsOnFailure: Bool = true) -> Bool {
        let selected = InputMethodInstaller.selectInputSource()
        if !selected && openSettingsOnFailure {
            openKeyboardInputSourcesSettings()
        }
        refreshInputMethodStatus()
        return selected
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
            guard let self, let window = event.window, window === NSApp.keyWindow,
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
        guard let shortcutMonitor else { return }
        NSEvent.removeMonitor(shortcutMonitor)
        self.shortcutMonitor = nil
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

    var body: some View {
        Group {
            switch controller.selectedTab {
            case .setup:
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
            case .models:
                modelsTab
            case .about:
                aboutTab
            }
        }
        .frame(minWidth: SetupLayout.settingsMinSize.width, maxWidth: .infinity,
               minHeight: SetupLayout.settingsMinSize.height, maxHeight: .infinity)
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

    private var modelsTab: some View {
        let usesLocalModels = controller.speechEngine.usesLocalModels
        return ZStack {
            modelsContent
                .disabled(!usesLocalModels)
                .opacity(usesLocalModels ? 1 : 0.32)
                .allowsHitTesting(usesLocalModels)
                .accessibilityHidden(!usesLocalModels)

            if !usesLocalModels {
                localModelsInfoCard
            }
        }
    }

    private var localModelsInfoCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "apple.logo")
                .font(.system(size: 24, weight: .medium))
                .frame(width: 48, height: 48)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)

            Text("Local Models Not Needed")
                .font(.title3.weight(.semibold))

            Text("You’re using Apple SpeechAnalyzer, the built-in speech engine. Switch to whisper.cpp or Parakeet in Setup to download and manage local models.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button("Open Setup") { controller.openSetup(step: .audio) }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(Layout.borderOpacity))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.16), radius: 18, y: 7)
    }

    private var modelsContent: some View {
        let models = ModelCatalog.availableLocalModels(modelsDir: controller.modelsDir)
        let displayPath = (controller.modelsDir.path as NSString).abbreviatingWithTildeInPath

        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if controller.speechEngine == .parakeet {
                        parakeetCard
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Whisper Models")
                            .font(.system(size: 18, weight: .semibold))
                        Text("Transcription runs locally on your Mac. Download or switch models anytime.")
                            .font(.system(size: 12.5))
                            .foregroundColor(.secondary)
                    }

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
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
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

    private var parakeetCard: some View {
        let status = controller.engineStatus
        let statusColor: Color = status.isReady ? .green : (status.isAvailable ? .orange : .secondary)

        return InsetGroupContainer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Parakeet (CoreML)").font(.headline)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(status.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 10)
                    if controller.isPreparingEngine {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Preparing Parakeet")
                    } else if status.isAvailable && !status.isReady {
                        Button("Download / Prepare", action: controller.prepareSelectedEngine)
                            .controlSize(.small)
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
