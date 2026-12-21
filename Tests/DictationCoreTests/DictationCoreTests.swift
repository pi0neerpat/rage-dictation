import XCTest
import Darwin
@testable import DictationCore

final class DictationCoreTests: XCTestCase {
    func testTranscriptFilterRemovesNonSpeechAndSpeakerDashes() {
        XCTAssertEqual(TranscriptFilter.clean("[noise] Hello (laughs) -- world ! ♪music♪"), "Hello world!")
        XCTAssertEqual(TranscriptFilter.clean("[noise] ♪"), "")
    }

    func testTranscriptFilterKeepsRealThankYouSentences() {
        let sentence = "Hey John, thank you for reviewing this."
        XCTAssertFalse(TranscriptFilter.isThankYouHallucinationCandidate(sentence))
        XCTAssertEqual(TranscriptFilter.clean(sentence), sentence)
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [TranscriptSegment(text: sentence, noSpeechProb: 0.20, avgLogprob: -0.35)],
                audioRMSdBFS: -40.0
            ),
            sentence
        )
    }

    func testTranscriptFilterDropsLowConfidenceThankYouHallucinations() {
        let candidates = [
            "Thank you.", "Thank you!", "Thanks.", "Thank you very much.",
            "Thanks so much.", "Thank you guys.", "Thanks a lot.",
            "Thanks very much.", "Thank you for your time.", "Thank you, bye.",
            "Thank you, thank you.",
        ]
        for phrase in candidates {
            XCTAssertTrue(TranscriptFilter.isThankYouHallucinationCandidate(phrase), "Expected candidate: \(phrase)")
            XCTAssertEqual(
                TranscriptFilter.clean(
                    segments: [TranscriptSegment(text: phrase, noSpeechProb: 0.05, avgLogprob: -0.18)],
                    audioRMSdBFS: -18.0
                ),
                ""
            )
            XCTAssertEqual(
                TranscriptFilter.clean(
                    segments: [TranscriptSegment(text: phrase, noSpeechProb: 0.02, avgLogprob: -0.20)],
                    audioRMSdBFS: -18.0
                ),
                ""
            )
            XCTAssertEqual(
                TranscriptFilter.clean(
                    segments: [TranscriptSegment(text: phrase, noSpeechProb: 0.01, avgLogprob: -0.08, minWordProb: 0.70)],
                    audioRMSdBFS: -18.0
                ),
                ""
            )
            XCTAssertEqual(
                TranscriptFilter.clean(
                    segments: [TranscriptSegment(text: phrase, noSpeechProb: 0.01, avgLogprob: -0.08)],
                    audioRMSdBFS: -28.0
                ),
                ""
            )
            XCTAssertEqual(TranscriptFilter.clean(phrase, audioRMSdBFS: -25.0), "")
        }
    }

    func testTranscriptFilterKeepsHighConfidenceStandaloneThankYou() {
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [TranscriptSegment(text: "Thank you.", noSpeechProb: 0.02, avgLogprob: -0.10, minWordProb: 0.90)],
                audioRMSdBFS: -18.0
            ),
            "Thank you."
        )
        XCTAssertEqual(TranscriptFilter.clean("Thank you.", audioRMSdBFS: -20.0), "Thank you.")
    }

    func testTranscriptFilterStripsTrailingThankYouSentencesOnlyAfterPunctuation() {
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [TranscriptSegment(text: "Fix the build. Thank you.", noSpeechProb: 0.03, avgLogprob: -0.10)],
                audioRMSdBFS: -18.0
            ),
            "Fix the build."
        )
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [TranscriptSegment(text: "Run tests! Thanks so much.", noSpeechProb: 0.01, avgLogprob: -0.10, trailingThankYouMinWordProb: 0.80)],
                audioRMSdBFS: -18.0
            ),
            "Run tests!"
        )
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [TranscriptSegment(text: "Fix the build. Thanks a lot.", noSpeechProb: 0.01, avgLogprob: -0.05, trailingThankYouMinWordProb: 0.95)],
                audioRMSdBFS: -18.0
            ),
            "Fix the build. Thanks a lot."
        )
        // Plain-text fallback strips trailing thank-you when quiet or nil RMS
        XCTAssertEqual(TranscriptFilter.clean("Fix the build. Thank you.", audioRMSdBFS: nil), "Fix the build.")
        XCTAssertEqual(TranscriptFilter.clean("Run tests! Thanks.", audioRMSdBFS: -25.0), "Run tests!")
        // Mid-sentence thank-you is never stripped
        let midSentence = "Fix the build. Thank you for reviewing this."
        XCTAssertFalse(TranscriptFilter.hasTrailingThankYouSentence(midSentence))
        XCTAssertEqual(TranscriptFilter.clean(midSentence), midSentence)
    }

    func testTranscriptFilterDropsTrailingLowConfidenceThankYou() {
        let segments = [
            TranscriptSegment(text: "Ship the release today.", noSpeechProb: 0.01, avgLogprob: -0.12),
            TranscriptSegment(text: "Thank you.", noSpeechProb: 0.02, avgLogprob: -0.10),
        ]
        XCTAssertEqual(
            TranscriptFilter.clean(segments: segments, audioRMSdBFS: -18.0),
            "Ship the release today."
        )
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [
                    TranscriptSegment(text: "Ship the release today."),
                    TranscriptSegment(text: "Thank you."),
                ],
                audioRMSdBFS: -18.0
            ),
            "Ship the release today."
        )
        XCTAssertEqual(
            TranscriptFilter.clean(
                segments: [
                    TranscriptSegment(text: "Ship the release today.", noSpeechProb: 0.01, avgLogprob: -0.12),
                    TranscriptSegment(text: "Thank you.", noSpeechProb: 0.01, avgLogprob: -0.05, minWordProb: 0.95, segmentRMSdBFS: -18.0),
                ],
                audioRMSdBFS: -26.0
            ),
            "Ship the release today. Thank you."
        )
    }

    func testTranscriptFilterDropsYouTubeOutrosStandaloneAndTrailing() {
        for outro in ["Thanks for watching!", "Thank you for watching.", "Thanks for listening.", "Thank you for listening!"] {
            XCTAssertEqual(TranscriptFilter.clean(outro), "")
            XCTAssertEqual(TranscriptFilter.clean("Here is the update. \(outro)"), "Here is the update.")
            XCTAssertEqual(
                TranscriptFilter.clean(
                    segments: [
                        TranscriptSegment(text: "Here is the update.", noSpeechProb: 0.01, avgLogprob: -0.10),
                        TranscriptSegment(text: outro, noSpeechProb: 0.01, avgLogprob: -0.05),
                    ],
                    audioRMSdBFS: -18.0
                ),
                "Here is the update."
            )
        }
        XCTAssertEqual(
            TranscriptFilter.clean("Thank you for watching the demo yesterday."),
            "Thank you for watching the demo yesterday."
        )
    }

    func testTranscriberParseServerResponseVerboseJSONAndFallback() throws {
        let verboseJSON = """
        {
          "text": "Send the PR. Thank you.",
          "segments": [
            {"id": 0, "text": " Send the PR.", "no_speech_prob": 0.02, "avg_logprob": -0.12},
            {"id": 1, "text": " Thank you.", "no_speech_prob": 0.25, "avg_logprob": -0.45}
          ]
        }
        """
        XCTAssertEqual(
            Transcriber.parseServerResponse(Data(verboseJSON.utf8), audioRMSdBFS: -20.0),
            "Send the PR."
        )

        let standaloneHighConf = """
        {
          "text": "Thank you.",
          "segments": [
            {"id": 0, "text": " Thank you.", "no_speech_prob": 0.01, "avg_logprob": -0.08}
          ]
        }
        """
        XCTAssertEqual(
            Transcriber.parseServerResponse(Data(standaloneHighConf.utf8), audioRMSdBFS: -18.0),
            "Thank you."
        )

        let plainJSON = #"{"text": "  Thank you.  "}"#
        XCTAssertEqual(Transcriber.parseServerResponse(Data(plainJSON.utf8), audioRMSdBFS: -38.0), "")
        XCTAssertEqual(Transcriber.parseServerResponse(Data(plainJSON.utf8), audioRMSdBFS: -20.0), "Thank you.")

        // Per-segment RMS slicing drops quiet trailing thank-you even when overall audio is loud
        let sampleRate = 1_000
        let loudSpeech = (0..<sampleRate).map { Float(0.25 * sin(2.0 * .pi * 220.0 * Double($0) / Double(sampleRate))) }
        let quietTail = [Float](repeating: 0.01, count: sampleRate) // -40 dBFS
        let combined = loudSpeech + quietTail
        XCTAssertGreaterThan(Transcriber.sliceRMSdBFS(samples: combined, sampleRate: sampleRate, startSeconds: 0.0, endSeconds: 1.0)!, -16.0)
        XCTAssertLessThan(Transcriber.sliceRMSdBFS(samples: combined, sampleRate: sampleRate, startSeconds: 1.0, endSeconds: 2.0)!, -35.0)
        XCTAssertNil(Transcriber.sliceRMSdBFS(samples: [], sampleRate: sampleRate, startSeconds: 0.0, endSeconds: 1.0))
        XCTAssertNil(Transcriber.sliceRMSdBFS(samples: combined, sampleRate: sampleRate, startSeconds: 1.0, endSeconds: 1.0))

        let slicedJSON = """
        {
          "segments": [
            {"id": 0, "start": 0.0, "end": 1.0, "text": " Ship it.", "no_speech_prob": 0.005, "avg_logprob": -0.05},
            {"id": 1, "start": 1.0, "end": 2.0, "text": " Thank you.", "no_speech_prob": 0.005, "avg_logprob": -0.04,
             "words": [{"word": " Thank", "probability": 0.99}, {"word": " you.", "probability": 0.98}]}
          ]
        }
        """
        XCTAssertEqual(
            Transcriber.parseServerResponse(Data(slicedJSON.utf8), samples: combined, sampleRate: sampleRate, audioRMSdBFS: -15.0),
            "Ship it."
        )

        // Word-level probability strips inline trailing thank-you sentence
        let wordProbJSON = """
        {
          "segments": [
            {
              "id": 0, "start": 0.0, "end": 1.0,
              "text": " Fix the build. Thank you guys.",
              "no_speech_prob": 0.005, "avg_logprob": -0.05,
              "words": [
                {"word": " Fix", "probability": 0.98},
                {"word": " the", "probability": 0.99},
                {"word": " build.", "probability": 0.97},
                {"word": " Thank", "probability": 0.95},
                {"word": " you", "probability": 0.96},
                {"word": " guys.", "probability": 0.62}
              ]
            }
          ]
        }
        """
        XCTAssertEqual(
            Transcriber.parseServerResponse(Data(wordProbJSON.utf8), samples: loudSpeech, sampleRate: sampleRate, audioRMSdBFS: -15.0),
            "Fix the build."
        )
    }

    func testTranscriberAudioStatsAndNearSilenceShortCircuit() throws {
        let silent = [Float](repeating: 0.0, count: 1600)
        let whisperQuiet = [Float](repeating: 0.001, count: 1600) // -60 dBFS
        let speech = (0..<1600).map { Float(0.2 * sin(2.0 * .pi * 440.0 * Double($0) / 16_000.0)) }

        let silentStats = Transcriber.audioStats(samples: silent)
        XCTAssertLessThan(silentStats.rmsDBFS, -52.0)
        XCTAssertLessThan(silentStats.peakDBFS, -38.0)
        XCTAssertTrue(Transcriber.isNearSilence(samples: []))
        XCTAssertTrue(Transcriber.isNearSilence(samples: silent))
        XCTAssertTrue(Transcriber.isNearSilence(samples: whisperQuiet))

        let speechStats = Transcriber.audioStats(samples: speech)
        XCTAssertGreaterThan(speechStats.rmsDBFS, -20.0)
        XCTAssertGreaterThan(speechStats.peakDBFS, -15.0)
        XCTAssertFalse(Transcriber.isNearSilence(samples: speech))

        let missingStateDir = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        let result = try Transcriber.transcribe(
            samples: silent,
            sampleRate: 16_000,
            model: "nonexistent",
            stateDirectory: missingStateDir
        )
        XCTAssertEqual(result.text, "")
        XCTAssertEqual(result.elapsed, 0)
    }

    func testSegmenterCutsAfterQuietAndFlushesRemainder() {
        var segments: [(Int, Int)] = []
        var segmenter = Segmenter(sampleRate: 1_000) { start, end, _ in segments.append((start, end)) }
        segmenter.feed(frame: 100, level: -20, now: 0)
        segmenter.feed(frame: 200, level: -20, now: 0.1)
        segmenter.feed(frame: 300, level: -120, now: 0.2)
        segmenter.feed(frame: 700, level: -120, now: 0.6)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].1, 420)
        segmenter.feed(frame: 800, level: -20, now: 0.7)
        segmenter.flush(frame: 900, now: 0.8)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[1].0, 580)
        XCTAssertEqual(segments[1].1, 900)
    }

    func testSegmenterCutsLongSpeechAtRecentLowEnergyPoint() {
        var segments: [(Int, Int)] = []
        var segmenter = Segmenter(sampleRate: 1_000) { start, end, _ in segments.append((start, end)) }
        for frame in stride(from: 100, through: 9_100, by: 100) {
            segmenter.feed(frame: frame, level: -20, now: Double(frame) / 1_000)
        }
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].0, 0)
        XCTAssertLessThan(segments[0].1, 9_100)
    }

    func testIsTartVMMatching() {
        XCTAssertTrue(UnicodeTyper.isTartVM(bundleIdentifier: nil, localizedName: "tart", executableName: "tart"))
        XCTAssertTrue(UnicodeTyper.isTartVM(bundleIdentifier: nil, localizedName: "Tart", executableName: nil))
        XCTAssertTrue(UnicodeTyper.isTartVM(bundleIdentifier: "org.cirruslabs.tart", localizedName: "VM", executableName: "Runner"))
        XCTAssertFalse(UnicodeTyper.isTartVM(bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", executableName: "Terminal"))
        XCTAssertFalse(UnicodeTyper.isTartVM(bundleIdentifier: nil, localizedName: nil, executableName: nil))
    }

    func testSelectHostBridgeAddress() {
        let withPrimary: [(name: String, ipv4: String)] = [
            ("lo0", "127.0.0.1"),
            ("en0", "10.0.0.5"),
            ("utun4", "100.84.148.33"),
            ("bridge101", "192.168.64.1"),
            ("bridge100", "192.168.2.1"),
        ]
        XCTAssertEqual(VMBridge.selectHostBridgeAddress(from: withPrimary), "192.168.2.1")

        let fallbackBridge: [(name: String, ipv4: String)] = [
            ("en0", "10.0.0.5"),
            ("bridge102", "192.168.65.1"),
            ("bridge101", "192.168.64.1"),
        ]
        XCTAssertEqual(VMBridge.selectHostBridgeAddress(from: fallbackBridge), "192.168.64.1")

        let noBridge: [(name: String, ipv4: String)] = [
            ("lo0", "127.0.0.1"),
            ("en0", "192.168.1.50"),
            ("utun0", "100.64.0.1"),
        ]
        XCTAssertNil(VMBridge.selectHostBridgeAddress(from: noBridge))
        XCTAssertNil(VMBridge.selectHostBridgeAddress(from: [("bridge100", "0.0.0.0"), ("bridge101", "not-an-ip")]))
    }

    func testParseDefaultGateway() {
        let sample = """
           route to: default
        destination: default
               mask: default
            gateway: 192.168.2.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
        """
        XCTAssertEqual(VMBridge.parseDefaultGateway(routeOutput: sample), "192.168.2.1")
        XCTAssertNil(VMBridge.parseDefaultGateway(routeOutput: "    gateway: fe80::1\n"))
        XCTAssertNil(VMBridge.parseDefaultGateway(routeOutput: "    gateway: link#6\n"))
        XCTAssertNil(VMBridge.parseDefaultGateway(routeOutput: "destination: default\n"))
    }

    func testVMBridgeRoundTripAndUnicode() {
        let connected = expectation(description: "client connected")
        let received = expectation(description: "received all chunks")
        let samples = ["Hello, world!", "Smart quotes “test” — café 🚀", "line 1\nline 2"]
        var got: [String] = []
        let lock = NSLock()

        let server = VMBridgeServer(host: "127.0.0.1", port: 0, retryInterval: 0.1) { isConnected in
            if isConnected { connected.fulfill() }
        }
        server.start()
        defer { server.stop() }
        XCTAssertGreaterThan(server.boundPort, 0)

        let client = VMBridgeClient(host: "127.0.0.1", port: server.boundPort, reconnectInterval: 0.1) { text in
            lock.lock()
            got.append(text)
            let done = got.count == samples.count
            lock.unlock()
            if done { received.fulfill() }
        }
        client.start()
        defer { client.stop() }

        wait(for: [connected], timeout: 3)
        for text in samples {
            XCTAssertTrue(server.send(text))
        }
        wait(for: [received], timeout: 3)
        XCTAssertEqual(got, samples)
    }

    func testVMBridgeSendWhenDisconnectedReturnsFalse() {
        let server = VMBridgeServer(host: "127.0.0.1", port: 0, retryInterval: 0.1)
        server.start()
        defer { server.stop() }
        XCTAssertFalse(server.isConnected)
        XCTAssertFalse(server.send("hello"))
    }

    func testVMBridgeIgnoresClientInboundData() {
        let connected = expectation(description: "raw client connected")
        let server = VMBridgeServer(host: "127.0.0.1", port: 0, retryInterval: 0.1) { isConnected in
            if isConnected { connected.fulfill() }
        }
        server.start()
        defer { server.stop() }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.boundPort.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(rc, 0)
        wait(for: [connected], timeout: 3)

        let junk = Array("unsolicited inbound payload\n".utf8)
        _ = junk.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(server.isConnected)
        XCTAssertTrue(server.send("after-junk"))

        var buf = [UInt8](repeating: 0, count: 256)
        let n = Darwin.read(fd, &buf, buf.count)
        XCTAssertGreaterThan(n, 0)
        let reply = String(decoding: buf[0..<n], as: UTF8.self)
        XCTAssertTrue(reply.contains("after-junk"))
    }

    func testVMBridgeClientReconnectsAndHandlesOversizedLine() {
        let firstConnect = expectation(description: "first connect")
        let reconnect = expectation(description: "reconnected after oversized line")
        let gotAfter = expectation(description: "received valid message after reconnect")
        var connectCount = 0
        let lock = NSLock()
        var receivedTexts: [String] = []

        let server = VMBridgeServer(host: "127.0.0.1", port: 0, retryInterval: 0.1) { isConnected in
            guard isConnected else { return }
            lock.lock()
            connectCount += 1
            let count = connectCount
            lock.unlock()
            if count == 1 { firstConnect.fulfill() }
            else if count == 2 { reconnect.fulfill() }
        }
        server.start()
        defer { server.stop() }

        let client = VMBridgeClient(host: "127.0.0.1", port: server.boundPort, reconnectInterval: 0.1) { text in
            lock.lock()
            receivedTexts.append(text)
            lock.unlock()
            if text == "recovered" { gotAfter.fulfill() }
        }
        client.start()
        defer { client.stop() }

        wait(for: [firstConnect], timeout: 3)

        // Send a line strictly larger than VMBridge.maxLineBytes without a newline until the end.
        var huge = Data(repeating: UInt8(ascii: "x"), count: VMBridge.maxLineBytes + 128)
        huge.append(0x0A)
        XCTAssertTrue(server.sendRaw(huge))

        wait(for: [reconnect], timeout: 5)
        XCTAssertTrue(server.send("recovered"))
        wait(for: [gotAfter], timeout: 3)
        XCTAssertEqual(receivedTexts, ["recovered"])
    }

    func testHotkeyStateMachinePTTHoldAndQuickTapCancel() {
        var sm = HotkeyStateMachine()
        XCTAssertEqual(sm.maxTapDuration, 0.30)
        XCTAssertEqual(sm.rightCommandDown(at: 1.0), .startRecording(handsFree: false))
        XCTAssertFalse(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 1.5), .stopRecording)

        XCTAssertEqual(sm.rightCommandDown(at: 2.0), .startRecording(handsFree: false))
        XCTAssertEqual(sm.rightCommandUp(at: 2.1), .cancelQuickTap)
        XCTAssertFalse(sm.isHandsFree)
    }

    func testHotkeyStateMachineDoubleTapHandsFreeAndSoloStop() {
        var sm = HotkeyStateMachine()
        // Tap 1
        XCTAssertEqual(sm.rightCommandDown(at: 10.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.rightCommandUp(at: 10.10), .cancelQuickTap)
        // Tap 2 within 0.40s window enters hands-free
        XCTAssertEqual(sm.rightCommandDown(at: 10.25), .startRecording(handsFree: true))
        XCTAssertTrue(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 10.35), .none)
        XCTAssertTrue(sm.isHandsFree)

        // Solo tap stops hands-free
        XCTAssertEqual(sm.rightCommandDown(at: 20.00), .none)
        XCTAssertTrue(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 20.12), .stopRecording)
        XCTAssertFalse(sm.isHandsFree)
    }

    func testHotkeyStateMachineIgnoresTypingAndChordsInHandsFree() {
        var sm = HotkeyStateMachine()
        XCTAssertEqual(sm.rightCommandDown(at: 1.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.rightCommandUp(at: 1.10), .cancelQuickTap)
        XCTAssertEqual(sm.rightCommandDown(at: 1.25), .startRecording(handsFree: true))
        XCTAssertEqual(sm.rightCommandUp(at: 1.35), .none)

        // Normal typing & other modifiers do not stop hands-free
        XCTAssertEqual(sm.otherKeyOrModifierPressed(at: 1.50), .none)
        XCTAssertTrue(sm.isHandsFree)

        // Right-Cmd + C chord does not stop hands-free
        XCTAssertEqual(sm.rightCommandDown(at: 2.00), .none)
        XCTAssertEqual(sm.otherKeyOrModifierPressed(at: 2.05), .none)
        XCTAssertEqual(sm.rightCommandUp(at: 2.15), .none)
        XCTAssertTrue(sm.isHandsFree)

        // Reset clears hands-free cleanly
        sm.reset()
        XCTAssertFalse(sm.isHandsFree)
    }

    func testHotkeyStateMachineSlowTapsAndKeyBetweenTapsDoNotTriggerHandsFree() {
        var sm = HotkeyStateMachine()
        // Slow second tap (> 0.40s) stays normal PTT
        XCTAssertEqual(sm.rightCommandDown(at: 1.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.rightCommandUp(at: 1.10), .cancelQuickTap)
        XCTAssertEqual(sm.rightCommandDown(at: 1.60), .startRecording(handsFree: false))
        XCTAssertFalse(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 2.10), .stopRecording)

        // Key press between quick taps resets double-tap window
        XCTAssertEqual(sm.rightCommandDown(at: 3.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.rightCommandUp(at: 3.10), .cancelQuickTap)
        XCTAssertEqual(sm.otherKeyOrModifierPressed(at: 3.15), .none)
        XCTAssertEqual(sm.rightCommandDown(at: 3.20), .startRecording(handsFree: false))
        XCTAssertFalse(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 3.25), .cancelQuickTap)

        // Short Right-Cmd + key chord (< maxTapDuration) cancels quick tap and ignores release
        XCTAssertEqual(sm.rightCommandDown(at: 5.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.otherKeyOrModifierPressed(at: 5.08), .cancelQuickTap)
        XCTAssertEqual(sm.rightCommandUp(at: 5.15), .none)
        XCTAssertFalse(sm.isHandsFree)

        // Long PTT hold (>= maxTapDuration) + accidental key press finishes recording instead of cancelling
        XCTAssertEqual(sm.rightCommandDown(at: 10.00), .startRecording(handsFree: false))
        XCTAssertEqual(sm.otherKeyOrModifierPressed(at: 11.50), .stopRecording)
        XCTAssertEqual(sm.rightCommandUp(at: 11.60), .none)
        XCTAssertFalse(sm.isHandsFree)
        // Does not falsely trigger hands-free on next tap
        XCTAssertEqual(sm.rightCommandDown(at: 11.70), .startRecording(handsFree: false))
        XCTAssertFalse(sm.isHandsFree)
        XCTAssertEqual(sm.rightCommandUp(at: 12.20), .stopRecording)
    }

    func testHotkeyDecisionSuppressesDoubleTapAndHandsFreeStopOnly() {
        var sm = HotkeyStateMachine()

        // Single-hold PTT (0.5s): down and up both pass through
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 1.0),
            HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 1.5),
            HotkeyDecision(action: .stopRecording, consumeEvent: false)
        )

        // Quick Right ⌘ + C chord: down, otherKey, and up all pass through
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 2.0),
            HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: false)
        )
        XCTAssertEqual(
            sm.otherKeyOrModifierPressedDecision(at: 2.08),
            HotkeyDecision(action: .cancelQuickTap, consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 2.15),
            HotkeyDecision(action: .none, consumeEvent: false)
        )

        // Double-tap hands-free (0.1s tap 1, 0.2s gap, tap 2): tap 1 passes through, tap 2 swallowed
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 10.0),
            HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 10.1),
            HotkeyDecision(action: .cancelQuickTap, consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 10.3),
            HotkeyDecision(action: .startRecording(handsFree: true), consumeEvent: true)
        )
        XCTAssertTrue(sm.isHandsFree)
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 10.4),
            HotkeyDecision(action: .none, consumeEvent: true)
        )
        XCTAssertTrue(sm.isHandsFree)

        // Hands-free stop tap: down and up both swallowed, up stops recording
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 15.0),
            HotkeyDecision(action: .none, consumeEvent: true)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 15.1),
            HotkeyDecision(action: .stopRecording, consumeEvent: true)
        )
        XCTAssertFalse(sm.isHandsFree)

        // Chord while in hands-free keeps swallowed down/up pair balanced
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 20.0),
            HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 20.1),
            HotkeyDecision(action: .cancelQuickTap, consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandDownDecision(at: 20.25),
            HotkeyDecision(action: .startRecording(handsFree: true), consumeEvent: true)
        )
        XCTAssertEqual(
            sm.otherKeyOrModifierPressedDecision(at: 20.28),
            HotkeyDecision(action: .none, consumeEvent: false)
        )
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 20.35),
            HotkeyDecision(action: .none, consumeEvent: true)
        )
        sm.reset()
        XCTAssertFalse(sm.isHandsFree)
        XCTAssertEqual(
            sm.rightCommandUpDecision(at: 20.5),
            HotkeyDecision(action: .none, consumeEvent: false)
        )
    }

    func testUnicodeTyperSyntheticEventTagIsNonZero() {
        XCTAssertNotEqual(UnicodeTyper.syntheticEventTag, 0)
    }

    func testModelCatalogListsBuiltInAndCustomAndIgnoresPartFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rage-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("x".utf8).write(to: dir.appendingPathComponent("ggml-custom.bin"))
        try Data("partial".utf8).write(to: dir.appendingPathComponent("ggml-partial.bin.part"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("readme.txt"))

        let models = ModelCatalog.availableLocalModels(modelsDir: dir)
        let names = models.map(\.name)
        XCTAssertEqual(Array(names.prefix(ModelCatalog.builtIn.count)), ModelCatalog.builtIn.map(\.name))
        XCTAssertTrue(names.contains("ggml-custom"))
        XCTAssertFalse(names.contains("ggml-partial"))
        XCTAssertFalse(names.contains("ggml-partial.bin"))
        XCTAssertTrue(ModelCatalog.isInstalled(name: "ggml-custom", modelsDir: dir))
        XCTAssertFalse(ModelCatalog.isInstalled(name: "ggml-base.en", modelsDir: dir))
    }

    func testModelCatalogResolveInitialLocalModelPriority() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rage-resolve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Empty dir -> falls back to defaultModelName
        XCTAssertEqual(ModelCatalog.resolveInitialLocalModel(savedName: nil, modelsDir: dir), ModelCatalog.defaultModelName)

        // Only ggml-base.en installed -> picks installed model
        try Data("base".utf8).write(to: dir.appendingPathComponent("ggml-base.en.bin"))
        XCTAssertEqual(ModelCatalog.resolveInitialLocalModel(savedName: nil, modelsDir: dir), "ggml-base.en")

        // Default model installed -> prefers default over base when no saved choice
        try Data("turbo".utf8).write(to: dir.appendingPathComponent("\(ModelCatalog.defaultModelName).bin"))
        XCTAssertEqual(ModelCatalog.resolveInitialLocalModel(savedName: nil, modelsDir: dir), ModelCatalog.defaultModelName)

        // Saved choice installed -> honors saved choice
        XCTAssertEqual(ModelCatalog.resolveInitialLocalModel(savedName: "ggml-base.en", modelsDir: dir), "ggml-base.en")

        // Saved choice missing -> falls back to default
        XCTAssertEqual(ModelCatalog.resolveInitialLocalModel(savedName: "ggml-small.en", modelsDir: dir), ModelCatalog.defaultModelName)
    }

    func testModelDownloaderAtomicDownloadAndHTTP404Cleanup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rage-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Minimal loopback HTTP server serving /ok.bin (200) and /missing.bin (404)
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { Darwin.close(listenFD) }
        var one: Int32 = 1
        _ = setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 4), 0)
        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &actualLen)
            }
        }
        let port = UInt16(bigEndian: actual.sin_port)
        let payload = Data(repeating: 0x42, count: 16_384)

        let serverQueue = DispatchQueue(label: "test.model-http")
        serverQueue.async {
            for _ in 0..<2 {
                let cfd = Darwin.accept(listenFD, nil, nil)
                guard cfd >= 0 else { break }
                var reqBuf = [UInt8](repeating: 0, count: 2048)
                let n = Darwin.read(cfd, &reqBuf, reqBuf.count)
                let req = n > 0 ? String(decoding: reqBuf[0..<n], as: UTF8.self) : ""
                var response: Data
                if req.contains("GET /ok.bin ") {
                    let header = "HTTP/1.1 200 OK\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                    response = Data(header.utf8) + payload
                } else {
                    response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found".utf8)
                }
                response.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var sent = 0
                    while sent < response.count {
                        let written = Darwin.send(cfd, base.advanced(by: sent), response.count - sent, 0)
                        if written <= 0 { break }
                        sent += written
                    }
                }
                Darwin.close(cfd)
            }
        }

        let downloader = ModelDownloader()

        // 1. Successful atomic download
        let okModel = WhisperModel(name: "ggml-test-ok", displayName: "Test OK", sizeLabel: "16 KB",
                                   downloadURL: URL(string: "http://127.0.0.1:\(port)/ok.bin")!)
        let okDone = expectation(description: "download succeeded")
        var sawProgress = false
        var downloadedURL: URL?
        downloader.download(model: okModel, to: dir, onProgress: { progress in
            if progress > 0 { sawProgress = true }
        }, onComplete: { result in
            if case .success(let url) = result { downloadedURL = url }
            okDone.fulfill()
        })
        wait(for: [okDone], timeout: 5)
        XCTAssertTrue(sawProgress)
        XCTAssertEqual(downloadedURL, dir.appendingPathComponent("ggml-test-ok.bin"))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("ggml-test-ok.bin")), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-test-ok.bin.part").path))

        // 2. HTTP 404 fails cleanly with no leftover .bin or .part
        let missingModel = WhisperModel(name: "ggml-test-404", displayName: "Test 404", sizeLabel: "0 B",
                                        downloadURL: URL(string: "http://127.0.0.1:\(port)/missing.bin")!)
        let failDone = expectation(description: "404 failed cleanly")
        var failedWith404 = false
        downloader.download(model: missingModel, to: dir, onProgress: { _ in }, onComplete: { result in
            if case .failure(let error) = result,
               let dlErr = error as? ModelDownloadError,
               case .httpStatus(404) = dlErr {
                failedWith404 = true
            }
            failDone.fulfill()
        })
        wait(for: [failDone], timeout: 5)
        XCTAssertTrue(failedWith404)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-test-404.bin").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-test-404.bin.part").path))
    }
}
