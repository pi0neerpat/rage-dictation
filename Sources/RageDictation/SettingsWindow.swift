import AppKit
import ApplicationServices
import AVFoundation
import DictationCore
import SwiftUI

enum SettingsTab: Hashable {
    case setup
    case models
    case about
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, ObservableObject {
    @Published var activeModelName = ModelCatalog.defaultModelName
    @Published var downloadingModelName: String?
    @Published var downloadProgress = 0.0
    @Published var downloadError: String?
    @Published var selectedTab: SettingsTab = .models
    @Published var setupStep = 1
    @Published var setupFocusToken = 0
    @Published var updateResult: UpdateCheckResult?
    @Published var isCheckingForUpdates = false
    @Published var finderError: String?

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

    init(
        stateDirectory: URL,
        modelsDir: URL,
        defaults: UserDefaults,
        select: @escaping (String) -> Void,
        download: @escaping (WhisperModel) -> Void,
        cancel: @escaping () -> Void,
        delete: @escaping (String) -> Void,
        onPermissionsUpdated: @escaping () -> Void
    ) {
        self.stateDirectory = stateDirectory
        self.modelsDir = modelsDir
        self.defaults = defaults
        self.select = select
        self.download = download
        self.cancel = cancel
        self.delete = delete
        self.onPermissionsUpdated = onPermissionsUpdated

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Rage Dictation"
        window.minSize = NSSize(width: 520, height: 440)
        window.maxSize = NSSize(width: 520, height: 440)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsContentView(controller: self))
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
            if tab == .setup {
                suppressOnboardingCompletionOnClose = true
            }
            existingOnboarding.close()
        }
        if let setupStep {
            self.setupStep = setupStep
            if setupStep == 3 { setupFocusToken &+= 1 }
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
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            created.title = "Welcome to Rage Dictation"
            created.minSize = NSSize(width: 520, height: 440)
            created.maxSize = NSSize(width: 520, height: 440)
            created.isReleasedWhenClosed = false
            created.collectionBehavior.insert(.moveToActiveSpace)
            created.delegate = self
            created.contentViewController = NSHostingController(
                rootView: OnboardingFlowView(
                    controller: self,
                    isStandalone: true,
                    onDone: { [weak self] in self?.finishOnboarding() },
                    onOpenModels: { [weak self] in
                        self?.finishOnboarding()
                        self?.show(tab: .models)
                    }
                )
                .frame(width: 520, height: 440)
            )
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

    func refresh(activeModelName: String, downloadingModelName: String?, downloadProgress: Double, downloadError: String?) {
        self.activeModelName = activeModelName
        self.downloadingModelName = downloadingModelName
        self.downloadProgress = downloadProgress
        self.downloadError = downloadError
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

private struct SettingsContentView: View {
    @ObservedObject var controller: SettingsWindowController
    @State private var modelToDelete: WhisperModel?
    @State private var savedConfirmation = false

    var body: some View {
        TabView(selection: $controller.selectedTab) {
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
                onOpenModels: { controller.selectedTab = .models },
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
        .frame(width: 520, height: 440)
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
        let models = ModelCatalog.availableLocalModels(modelsDir: controller.modelsDir)
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(models, id: \.name) { model in
                        modelRow(model)
                        if model.name != models.last?.name {
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            if let downloadError = controller.downloadError {
                Text(downloadError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 5)
            }
            Divider().padding(.top, 8)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button("Reveal in Finder") {
                        do {
                            try FileManager.default.createDirectory(at: controller.modelsDir, withIntermediateDirectories: true)
                            controller.finderError = nil
                            NSWorkspace.shared.open(controller.modelsDir)
                        } catch {
                            controller.finderError = error.localizedDescription
                        }
                    }
                    Spacer()
                }
                if let finderError = controller.finderError {
                    Text(finderError).font(.caption).foregroundStyle(.red).lineLimit(1)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .padding(.top, 8)
    }

    private func modelRow(_ model: WhisperModel) -> some View {
        let installed = ModelCatalog.isInstalled(name: model.name, modelsDir: controller.modelsDir)
        let activeDownload = controller.downloadingModelName == model.name
        let size = ModelCatalog.fileSizeBytes(forModelNamed: model.name, in: controller.modelsDir)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.displayName).font(.system(size: 13, weight: .medium))
                    if installed && controller.activeModelName == model.name {
                        Text("Active").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(model.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if activeDownload {
                Text(model.sizeLabel).font(.caption).foregroundStyle(.secondary)
                ProgressView(value: controller.downloadProgress).frame(width: 70)
                Button("Cancel", action: controller.cancel)
            } else if installed {
                Text("Downloaded · " + (size.map(ModelCatalog.formattedByteCount) ?? model.sizeLabel))
                    .font(.caption).foregroundStyle(.secondary)
                if controller.activeModelName != model.name {
                    Button("Select") { controller.select(model.name) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Button {
                    modelToDelete = model
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless).help("Delete downloaded model")
                .accessibilityLabel("Delete \(model.displayName)")
            } else {
                Text(model.sizeLabel).font(.caption).foregroundStyle(.secondary)
                Button("Download") { controller.download(model) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(controller.downloadingModelName != nil)
            }
        }
        .padding(.vertical, 9)
    }

    private var aboutTab: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(width: 64, height: 64)
            Text("Rage Dictation").font(.system(size: 20, weight: .bold))
            Text(controller.versionDescription).font(.caption).foregroundStyle(.secondary)
            Text("Fast, private speech-to-text for macOS.").font(.system(size: 13))
            Text("Developer: Patrick Gallagher (@pi0neerpat)").font(.caption).foregroundStyle(.secondary)
            Link("github.com/pi0neerpat/rage-dictation", destination: URL(string: "https://github.com/pi0neerpat/rage-dictation")!)
                .font(.caption)
            Divider().frame(width: 300).padding(.vertical, 6)
            HStack(spacing: 8) {
                Button("Check for Updates", action: controller.checkForUpdates)
                    .disabled(controller.isCheckingForUpdates)
                updateStatus
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    @ViewBuilder
    private var updateStatus: some View {
        if controller.isCheckingForUpdates {
            Text("Checking…").font(.caption).foregroundStyle(.secondary)
        } else if let result = controller.updateResult {
            switch result {
            case .upToDate(let current):
                Text("Up to date (v\(current))").font(.caption).foregroundStyle(.secondary)
            case .updateAvailable(let latest, let releaseURL, let dmgURL, _):
                HStack(spacing: 6) {
                    Text("Update available (\(latest))").font(.caption).foregroundStyle(.secondary)
                    Button("Download Update") { NSWorkspace.shared.open(dmgURL ?? releaseURL) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            case .noReleasesYet:
                Text("No releases yet").font(.caption).foregroundStyle(.secondary)
            case .failed(let message):
                Text("Couldn't check for updates: \(message)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

private struct OnboardingFlowView: View {
    @ObservedObject var controller: SettingsWindowController
    let isStandalone: Bool
    let onDone: () -> Void
    let onOpenModels: () -> Void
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
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            Divider()
            footerBar
                .padding(.horizontal, 20)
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
        HStack(spacing: 12) {
            ForEach(steps, id: \.number) { item in
                let isActive = controller.setupStep == item.number
                Button {
                    controller.setupStep = item.number
                } label: {
                    HStack(spacing: 6) {
                        Text("\(item.number)")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(isActive ? Color.accentColor : Color.secondary.opacity(0.2)))
                            .foregroundColor(isActive ? .white : .primary)
                        Text(item.title)
                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                            .foregroundColor(isActive ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                if item.number != steps.last?.number {
                    Text("·").foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
    }

    private var welcomeStep: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
            VStack(spacing: 4) {
                Text("Welcome to Rage Dictation")
                    .font(.system(size: 19, weight: .bold))
                Text("Fast, private speech-to-text for macOS.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                featureRow(icon: "mic.fill", title: "Push-to-Talk", detail: "Hold Right ⌘ to record, release to transcribe.")
                featureRow(icon: "waveform.circle.fill", title: "Hands-Free Double-Tap", detail: "Double-tap Right ⌘ to keep dictating; tap to stop.")
                featureRow(icon: "lock.shield.fill", title: "100% Local Whisper", detail: "Runs on your Mac with zero cloud uploads.")
                featureRow(icon: "text.cursor", title: "Streams into Any App", detail: "Types directly wherever your cursor is.")
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundColor(.accentColor)
                .frame(width: 22, alignment: .center)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Grant Permissions")
                    .font(.system(size: 17, weight: .bold))
                Text("Rage Dictation needs Microphone and Accessibility access to listen and type.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            permissionRow(
                title: "Microphone",
                granted: micStatus == .authorized,
                statusText: micStatus == .authorized ? "Allowed" : "Not Allowed",
                buttonTitle: "Allow Microphone",
                action: requestMicrophone
            )
            permissionRow(
                title: "Accessibility",
                granted: accessibilityTrusted,
                statusText: accessibilityTrusted ? "Allowed" : "Required to type",
                buttonTitle: "Allow Accessibility",
                action: requestAccessibility
            )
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
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.system(size: 18))
                .foregroundColor(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(statusText)
                    .font(.caption)
                    .foregroundColor(granted ? .green : .secondary)
            }
            Spacer()
            if !granted {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(NSColor.separatorColor), lineWidth: 1)
        )
    }

    private var tryItStep: some View {
        let ready = controller.hasReadyLocalSetup()
        return VStack(alignment: .leading, spacing: 10) {
            Text("Try It Now")
                .font(.system(size: 17, weight: .bold))
            Text("Hold **Right ⌘** (or double-tap **Right ⌘**) and speak — your dictation will type right here:")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                AutofocusTextView(text: $scratchpadText, focusToken: localFocusToken)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if scratchpadText.isEmpty {
                    Text("Click nowhere — start speaking and watch words appear here…")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 140)
            if !ready.hasModel || !ready.hasExecutable {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(missingSetupMessage(hasModel: ready.hasModel, hasExecutable: ready.hasExecutable))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Models", action: onOpenModels)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.1)))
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
                        Text("Saved").font(.caption).foregroundStyle(.secondary)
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
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 8
        scrollView.layer?.borderWidth = 1
        scrollView.layer?.borderColor = NSColor.separatorColor.cgColor

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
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
