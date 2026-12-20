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
    static func preparedTranscriber(
        reserveLocale: Bool = false,
        reportingOptions: Set<SpeechTranscriber.ReportingOption> = []
    ) async throws -> SpeechTranscriber {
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
        let transcriber = reportingOptions.isEmpty
            ? SpeechTranscriber(locale: locale, preset: .transcription)
            : SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: reportingOptions,
                attributeOptions: []
            )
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

public final class SpeechAnalyzerStreamingSession: @unchecked Sendable {
    private static let minChunkFrames = 4096

    private let lock = NSLock()
    private var pendingSamples: [Float] = []
    private var isStopped = false
    private var finalizedSegments: [String] = []
    private var startError: Error?

    #if canImport(Speech)
    private var sourceFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var _analyzer: AnyObject?
    private var _continuation: Any?
    private var consumerTask: Task<Void, Error>?
    private var startTask: Task<Void, Error>?
    #endif

    public init() {}

    /// Formats the incremental string to insert for a newly finalized segment relative to prior text.
    public static func joinChunk(previous: String, next: String) -> String {
        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard !previous.isEmpty else { return trimmed }
        if let first = trimmed.first, ".,!?;:)]}%".contains(first) {
            return trimmed
        }
        if previous.last?.isWhitespace == true {
            return trimmed
        }
        return " " + trimmed
    }

    public func start(
        sampleRate: Double,
        onVolatile: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String) -> Void
    ) async throws {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let task = Task<Void, Error> { [weak self] in
                guard let self else { return }
                let transcriber = try await SpeechAnalyzerEngine.preparedTranscriber(
                    reportingOptions: [.volatileResults]
                )
                guard let source = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: 1,
                    interleaved: false
                ) else {
                    throw TranscriptionError.invalidAudio
                }
                let target = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [transcriber],
                    considering: source
                ) ?? source
                guard let converter = AVAudioConverter(from: source, to: target) else {
                    throw TranscriptionError.invalidAudio
                }
                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                try await analyzer.prepareToAnalyze(in: target)

                let consumer = Task<Void, Error> { [weak self] in
                    for try await result in transcriber.results {
                        let raw = String(result.text.characters)
                        if result.isFinal {
                            let cleaned = TranscriptFilter.clean(raw)
                            onVolatile("")
                            guard !cleaned.isEmpty else { continue }
                            let insertion: String? = self?.withLock { state in
                                let previous = state.finalizedSegments.joined(separator: " ")
                                let piece = Self.joinChunk(previous: previous, next: cleaned)
                                state.finalizedSegments.append(cleaned)
                                return piece
                            }
                            if let insertion, !insertion.isEmpty {
                                onFinal(insertion)
                            }
                        } else {
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                onVolatile(trimmed)
                            }
                        }
                    }
                }

                let cancelledEarly: Bool = self.withLock { state in
                    if state.isStopped { return true }
                    state.sourceFormat = source
                    state.targetFormat = target
                    state.converter = converter
                    state._analyzer = analyzer
                    state._continuation = continuation
                    state.consumerTask = consumer
                    return false
                }
                if cancelledEarly {
                    continuation.finish()
                    consumer.cancel()
                    await analyzer.cancelAndFinishNow()
                    return
                }

                try await analyzer.start(inputSequence: stream)
                self.drainPendingLocked(flushRemainder: false)
            }

            withLock { $0.startTask = task }
            do {
                try await task.value
            } catch {
                withLock { $0.startError = error }
                throw error
            }
            return
        }
        #endif
        throw TranscriptionError.engineUnavailable(SpeechAnalyzerEngine.status().summary)
    }

    public func append(samples: [Float]) {
        guard !samples.isEmpty else { return }
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            lock.lock()
            if isStopped {
                lock.unlock()
                return
            }
            pendingSamples.append(contentsOf: samples)
            let ready = _continuation != nil && pendingSamples.count >= Self.minChunkFrames
            lock.unlock()
            if ready {
                drainPendingLocked(flushRemainder: false)
            }
        }
        #endif
    }

    public func finish() async throws -> String {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let pendingStart = withLock { $0.startTask }
            if let pendingStart {
                try await pendingStart.value
            }
            if let error = withLock({ $0.startError }) {
                throw error
            }
            drainPendingLocked(flushRemainder: true)
            let state: (analyzer: SpeechAnalyzer?, continuation: AsyncStream<AnalyzerInput>.Continuation?, consumer: Task<Void, Error>?) = withLock { s in
                s.isStopped = true
                let cont = s._continuation as? AsyncStream<AnalyzerInput>.Continuation
                s._continuation = nil
                return (s._analyzer as? SpeechAnalyzer, cont, s.consumerTask)
            }
            state.continuation?.finish()
            if let analyzer = state.analyzer {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            if let consumer = state.consumer {
                try await consumer.value
            }
            return withLock { $0.finalizedSegments.joined(separator: " ") }
        }
        #endif
        throw TranscriptionError.engineUnavailable(SpeechAnalyzerEngine.status().summary)
    }

    public func cancel() async {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let state: (analyzer: SpeechAnalyzer?, continuation: AsyncStream<AnalyzerInput>.Continuation?, consumer: Task<Void, Error>?, start: Task<Void, Error>?) = withLock { s in
                s.isStopped = true
                s.pendingSamples.removeAll(keepingCapacity: false)
                let cont = s._continuation as? AsyncStream<AnalyzerInput>.Continuation
                s._continuation = nil
                let analyzer = s._analyzer as? SpeechAnalyzer
                s._analyzer = nil
                let consumer = s.consumerTask
                s.consumerTask = nil
                let start = s.startTask
                s.startTask = nil
                return (analyzer, cont, consumer, start)
            }
            state.start?.cancel()
            state.continuation?.finish()
            state.consumer?.cancel()
            if let analyzer = state.analyzer {
                await analyzer.cancelAndFinishNow()
            }
        }
        #endif
    }

    private func withLock<T>(_ body: (SpeechAnalyzerStreamingSession) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    #if canImport(Speech)
    @available(macOS 26.0, *)
    private func drainPendingLocked(flushRemainder: Bool) {
        lock.lock()
        guard let continuation = _continuation as? AsyncStream<AnalyzerInput>.Continuation,
              let sourceFormat, let targetFormat, let converter else {
            lock.unlock()
            return
        }
        let count = pendingSamples.count
        guard count > 0, (flushRemainder || count >= Self.minChunkFrames) else {
            lock.unlock()
            return
        }
        let chunk = pendingSamples
        pendingSamples.removeAll(keepingCapacity: true)
        lock.unlock()

        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(chunk.count)),
              let channel = inputBuffer.floatChannelData?[0] else { return }
        inputBuffer.frameLength = AVAudioFrameCount(chunk.count)
        chunk.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            channel.update(from: base, count: chunk.count)
        }

        let bufferToSend: AVAudioPCMBuffer
        if sourceFormat == targetFormat {
            bufferToSend = inputBuffer
        } else {
            let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
            let capacity = AVAudioFrameCount(max(16, Int(ceil(Double(chunk.count) * ratio)) + 32))
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return inputBuffer
            }
            guard status != .error, error == nil, converted.frameLength > 0 else { return }
            bufferToSend = converted
        }
        continuation.yield(AnalyzerInput(buffer: bufferToSend))
    }
    #endif
}
