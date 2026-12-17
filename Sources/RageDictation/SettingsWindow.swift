import AppKit
import DictationCore
import SwiftUI

enum SettingsTab: Hashable {
    case models
    case about
}

@MainActor
final class SettingsWindowController: NSWindowController, ObservableObject {
    @Published var activeModelName = ModelCatalog.defaultModelName
    @Published var downloadingModelName: String?
    @Published var downloadProgress = 0.0
    @Published var downloadError: String?
    @Published var selectedTab: SettingsTab = .models
    @Published var updateResult: UpdateCheckResult?
    @Published var isCheckingForUpdates = false
    @Published var finderError: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
    var versionDescription: String {
        "Version \(appVersion) (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))"
    }

    let modelsDir: URL
    let select: (String) -> Void
    let download: (WhisperModel) -> Void
    let cancel: () -> Void
    let delete: (String) -> Void

    init(
        modelsDir: URL,
        select: @escaping (String) -> Void,
        download: @escaping (WhisperModel) -> Void,
        cancel: @escaping () -> Void,
        delete: @escaping (String) -> Void
    ) {
        self.modelsDir = modelsDir
        self.select = select
        self.download = download
        self.cancel = cancel
        self.delete = delete

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Rage Dictation"
        window.minSize = NSSize(width: 500, height: 400)
        window.maxSize = NSSize(width: 500, height: 400)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.contentViewController = NSHostingController(rootView: SettingsContentView(controller: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ tab: SettingsTab) {
        selectedTab = tab
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func refresh(activeModelName: String, downloadingModelName: String?, downloadProgress: Double, downloadError: String?) {
        self.activeModelName = activeModelName
        self.downloadingModelName = downloadingModelName
        self.downloadProgress = downloadProgress
        self.downloadError = downloadError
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

    var body: some View {
        TabView(selection: $controller.selectedTab) {
            modelsTab
                .tabItem { Text("Models") }
                .tag(SettingsTab.models)
            aboutTab
                .tabItem { Text("About") }
                .tag(SettingsTab.about)
        }
        .frame(width: 500, height: 400)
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
