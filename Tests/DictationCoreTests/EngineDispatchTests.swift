import XCTest
@testable import DictationCore

final class EngineDispatchTests: XCTestCase {
    func testNearSilenceBypassesEveryEngine() throws {
        for engine in SpeechEngine.allCases {
            let result = try Transcriber.transcribe(
                samples: [0, 0.0001, -0.0001],
                sampleRate: 16_000,
                model: "missing",
                stateDirectory: FileManager.default.temporaryDirectory,
                engine: engine
            )
            XCTAssertEqual(result.text, "")
            XCTAssertEqual(result.elapsed, 0)
        }
    }

    func testResamplesFrom48kTo16k() throws {
        let samples: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6]
        XCTAssertEqual(try Transcriber.resampleTo16k(samples: samples, sampleRate: 48_000), [0.1, 0.4])
    }

    func testPreservesSamplesAt16k() throws {
        let samples: [Float] = [0.1, -0.4, 1]
        XCTAssertEqual(try Transcriber.resampleTo16k(samples: samples, sampleRate: 16_000), samples)
    }

    func testRejectsInvalidAudioForResampling() {
        for (samples, rate): ([Float], Int) in [([], 16_000), ([0.1], 0), ([0.1], -1)] {
            XCTAssertThrowsError(try Transcriber.resampleTo16k(samples: samples, sampleRate: rate)) {
                guard case TranscriptionError.invalidAudio = $0 else {
                    return XCTFail("Expected invalidAudio, got \($0)")
                }
            }
        }
    }

    func testStatusHasSummaryAndWhisperRequiresAModel() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for engine in SpeechEngine.allCases {
            let status = Transcriber.engineStatus(for: engine, stateDirectory: directory)
            XCTAssertFalse(status.summary.isEmpty)
            if !status.isAvailable { XCTAssertFalse(status.isReady) }
        }

        let whisper = Transcriber.engineStatus(for: .whisperCpp, stateDirectory: directory)
        XCTAssertFalse(whisper.isReady)
        XCTAssertTrue(whisper.summary.localizedCaseInsensitiveContains("model"))
    }
}
