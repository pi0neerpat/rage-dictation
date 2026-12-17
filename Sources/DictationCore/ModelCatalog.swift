import Foundation

public struct WhisperModel: Equatable {
    public let name: String
    public let displayName: String
    public let sizeLabel: String
    public let downloadURL: URL

    public init(name: String, displayName: String, sizeLabel: String, downloadURL: URL? = nil) {
        self.name = name
        self.displayName = displayName
        self.sizeLabel = sizeLabel
        self.downloadURL = downloadURL
            ?? URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(name).bin")!
    }
}

public enum ModelCatalog {
    public static let defaultModelName = "ggml-large-v3-turbo-q5_0"

    public static let builtIn: [WhisperModel] = [
        WhisperModel(name: "ggml-large-v3-turbo-q5_0", displayName: "Large v3 Turbo Q5", sizeLabel: "547 MB"),
        WhisperModel(name: "ggml-large-v3-turbo", displayName: "Large v3 Turbo", sizeLabel: "1.5 GB"),
        WhisperModel(name: "ggml-small.en", displayName: "Small (English)", sizeLabel: "465 MB"),
        WhisperModel(name: "ggml-base.en", displayName: "Base (English)", sizeLabel: "141 MB"),
        WhisperModel(name: "ggml-tiny.en", displayName: "Tiny (English)", sizeLabel: "74 MB"),
    ]

    public static func modelPath(name: String, modelsDir: URL) -> URL {
        let filename = name.hasSuffix(".bin") ? name : "\(name).bin"
        return modelsDir.appendingPathComponent(filename)
    }

    public static func isInstalled(name: String, modelsDir: URL) -> Bool {
        var isDir: ObjCBool = false
        let path = modelPath(name: name, modelsDir: modelsDir).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    public static func availableLocalModels(modelsDir: URL) -> [WhisperModel] {
        let known = Set(builtIn.map(\.name))
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: modelsDir.path)) ?? []
        let extras = entries
            .filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") && !$0.hasSuffix(".part") }
            .map { String($0.dropLast(4)) }
            .filter { !known.contains($0) && isInstalled(name: $0, modelsDir: modelsDir) }
            .sorted()
            .map { WhisperModel(name: $0, displayName: $0, sizeLabel: "Local") }
        return builtIn + extras
    }

    public static func resolveInitialLocalModel(savedName: String?, modelsDir: URL) -> String {
        if let savedName, isInstalled(name: savedName, modelsDir: modelsDir) {
            return savedName
        }
        if isInstalled(name: defaultModelName, modelsDir: modelsDir) {
            return defaultModelName
        }
        let available = availableLocalModels(modelsDir: modelsDir)
        if let installed = available.first(where: { isInstalled(name: $0.name, modelsDir: modelsDir) }) {
            return installed.name
        }
        return defaultModelName
    }
}

public enum ModelDownloadError: LocalizedError {
    case alreadyDownloading(String)
    case httpStatus(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .alreadyDownloading(let name): return "Already downloading \(name)"
        case .httpStatus(let code): return "Download failed (HTTP \(code))"
        case .invalidResponse: return "Invalid download response"
        }
    }
}

public final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var targetDir: URL?
    private var partURL: URL?
    private var finalURL: URL?
    private var onProgress: ((Double) -> Void)?
    private var onComplete: ((Result<URL, Error>) -> Void)?
    private var pendingResult: Result<URL, Error>?
    private var _activeModelName: String?
    private var _activeProgress: Double = 0

    public var activeModelName: String? {
        lock.lock()
        defer { lock.unlock() }
        return _activeModelName
    }

    public var activeProgress: Double {
        lock.lock()
        defer { lock.unlock() }
        return _activeProgress
    }

    public func download(
        model: WhisperModel,
        to modelsDir: URL,
        onProgress: @escaping (Double) -> Void,
        onComplete: @escaping (Result<URL, Error>) -> Void
    ) {
        lock.lock()
        if let active = _activeModelName {
            lock.unlock()
            DispatchQueue.main.async { onComplete(.failure(ModelDownloadError.alreadyDownloading(active))) }
            return
        }
        let destination = ModelCatalog.modelPath(name: model.name, modelsDir: modelsDir)
        let part = modelsDir.appendingPathComponent("\(model.name).bin.part")
        _activeModelName = model.name
        _activeProgress = 0
        targetDir = modelsDir
        partURL = part
        finalURL = destination
        self.onProgress = onProgress
        self.onComplete = onComplete
        pendingResult = nil

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: model.downloadURL)
        self.session = session
        self.task = task
        lock.unlock()

        try? FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: part)
        task.resume()
    }

    public func cancel() {
        lock.lock()
        let task = self.task
        let part = self.partURL
        lock.unlock()
        task?.cancel()
        if let part { try? FileManager.default.removeItem(at: part) }
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let progress: Double = totalBytesExpectedToWrite > 0
            ? min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : 0
        lock.lock()
        _activeProgress = progress
        let callback = onProgress
        lock.unlock()
        if let callback {
            DispatchQueue.main.async { callback(progress) }
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        let part = partURL
        let destination = finalURL
        let dir = targetDir
        lock.unlock()

        guard let part, let destination, let dir else { return }
        guard let http = downloadTask.response as? HTTPURLResponse else {
            storeResult(.failure(ModelDownloadError.invalidResponse))
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: part)
            storeResult(.failure(ModelDownloadError.httpStatus(http.statusCode)))
            return
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: part)
            try FileManager.default.moveItem(at: location, to: part)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: part)
            } else {
                try FileManager.default.moveItem(at: part, to: destination)
            }
            storeResult(.success(destination))
        } catch {
            try? FileManager.default.removeItem(at: part)
            storeResult(.failure(error))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let callback = onComplete
        let result: Result<URL, Error>
        if let error {
            result = .failure(error)
        } else if let pendingResult {
            result = pendingResult
        } else {
            result = .failure(ModelDownloadError.invalidResponse)
        }
        let part = partURL
        let activeSession = self.session
        self.session = nil
        self.task = nil
        self.targetDir = nil
        self.partURL = nil
        self.finalURL = nil
        self.onProgress = nil
        self.onComplete = nil
        self.pendingResult = nil
        self._activeModelName = nil
        self._activeProgress = 0
        lock.unlock()

        if case .failure = result, let part {
            try? FileManager.default.removeItem(at: part)
        }
        activeSession?.finishTasksAndInvalidate()
        if let callback {
            DispatchQueue.main.async { callback(result) }
        }
    }

    private func storeResult(_ result: Result<URL, Error>) {
        lock.lock()
        pendingResult = result
        lock.unlock()
    }
}
