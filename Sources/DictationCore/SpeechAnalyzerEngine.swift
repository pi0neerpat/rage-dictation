import Foundation
#if canImport(Speech)
import AVFoundation
import Speech
#endif

public enum SpeechAnalyzerEngine {
    public static func status() -> EngineStatus {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            guard SpeechTranscriber.isAvailable else {
                return EngineStatus(isAvailable: false, isReady: false, summary: "Unavailable on this Mac.")
            }
            return EngineStatus(isAvailable: true, isReady: true,
                                summary: "Built-in on-device Apple SpeechAnalyzer (macOS 26+).")
        }
        #endif
        return EngineStatus(isAvailable: false, isReady: false, summary: "Requires macOS 26 or later.")
    }

    public static func transcribe(wavURL: URL) throws -> (text: String, elapsed: TimeInterval) {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let started = Date()
            let rawText = try Transcriber.waitForEngine { try await analyze(wavURL: wavURL) }
            return (TranscriptFilter.clean(rawText), Date().timeIntervalSince(started))
        }
        #endif
        throw TranscriptionError.engineUnavailable(status().summary)
    }

    public static func prepare(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            Task {
                do {
                    _ = try await preparedTranscriber(reserveLocale: true)
                    completion(.success(()))
                } catch {
                    completion(.failure(error))
                }
            }
            return
        }
        #endif
        completion(.failure(TranscriptionError.engineUnavailable(status().summary)))
    }

    #if canImport(Speech)
    @available(macOS 26.0, *)
    private static func preparedTranscriber(reserveLocale: Bool = false) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else {
            throw TranscriptionError.engineUnavailable(status().summary)
        }
        var locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if locale == nil {
            locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
        }
        guard let locale else {
            throw TranscriptionError.engineUnavailable("SpeechAnalyzer found no supported transcription language.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let assetStatus = await AssetInventory.status(forModules: [transcriber])
        guard assetStatus != .unsupported else {
            throw TranscriptionError.engineUnavailable("SpeechAnalyzer assets are unsupported for \(locale.identifier).")
        }
        if reserveLocale { try await AssetInventory.reserve(locale: locale) }
        if assetStatus != .installed {
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
        }
        return transcriber
    }

    @available(macOS 26.0, *)
    private static func analyze(wavURL: URL) async throws -> String {
        let transcriber = try await preparedTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audioFile = try AVAudioFile(forReading: wavURL)
        let collector = Task {
            var chunks: [String] = []
            for try await result in transcriber.results {
                let chunk = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !chunk.isEmpty { chunks.append(chunk) }
            }
            return chunks.joined(separator: " ")
        }

        do {
            if let lastTime = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastTime)
            } else {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            return try await collector.value
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
    #endif
}
