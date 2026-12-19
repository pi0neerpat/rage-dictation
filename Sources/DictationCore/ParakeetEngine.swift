import Foundation
#if canImport(FluidAudio) && arch(arm64)
import FluidAudio

actor ParakeetRuntime {
    static let shared = ParakeetRuntime()

    private var manager: AsrManager?
    private var loading: Task<AsrManager, Error>?

    func loadIfNeeded() async throws -> AsrManager {
        if let manager { return manager }
        if let loading {
            let manager = try await loading.value
            guard !loading.isCancelled else { throw CancellationError() }
            return manager
        }

        let task = Task {
            let models = try await AsrModels.downloadAndLoad(version: .v3)
            try Task.checkCancellation()
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            try Task.checkCancellation()
            return manager
        }
        loading = task
        defer { if !task.isCancelled { loading = nil } }

        let manager = try await task.value
        guard !task.isCancelled else { throw CancellationError() }
        self.manager = manager
        return manager
    }

    func transcribe(samples16k: [Float]) async throws -> String {
        let manager = try await loadIfNeeded()
        var decoderState = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(samples16k, decoderState: &decoderState)
        return result.text
    }

    func unload() async {
        loading?.cancel()
        loading = nil
        let loaded = manager
        manager = nil
        await loaded?.cleanup()
    }
}
#endif

public enum ParakeetEngine {
    public static func status() -> EngineStatus {
        #if canImport(FluidAudio) && arch(arm64)
        let ready = AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
        return EngineStatus(
            isAvailable: true,
            isReady: ready,
            summary: ready ? "Parakeet TDT v3 model ready (CoreML)." : "Downloads Parakeet TDT v3 (~480 MB) on first use."
        )
        #else
        return EngineStatus(isAvailable: false, isReady: false, summary: "Requires Apple Silicon (arm64).")
        #endif
    }

    public static func transcribe(samples: [Float], sampleRate: Int) throws -> (text: String, elapsed: TimeInterval) {
        #if canImport(FluidAudio) && arch(arm64)
        let started = Date()
        let samples16k = try Transcriber.resampleTo16k(samples: samples, sampleRate: sampleRate)
        let rawText = try Transcriber.waitForEngine {
            try await ParakeetRuntime.shared.transcribe(samples16k: samples16k)
        }
        return (TranscriptFilter.clean(rawText), Date().timeIntervalSince(started))
        #else
        throw TranscriptionError.engineUnavailable("Parakeet CoreML requires Apple Silicon.")
        #endif
    }

    public static func prepare(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        #if canImport(FluidAudio) && arch(arm64)
        Task {
            do {
                _ = try await ParakeetRuntime.shared.loadIfNeeded()
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
        #else
        completion(.failure(TranscriptionError.engineUnavailable("Parakeet CoreML requires Apple Silicon.")))
        #endif
    }

    public static func unload() {
        #if canImport(FluidAudio) && arch(arm64)
        Task { await ParakeetRuntime.shared.unload() }
        #endif
    }
}
