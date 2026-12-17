import XCTest
import Darwin
@testable import DictationCore

final class DictationCoreTests: XCTestCase {
    func testTranscriptFilterRemovesNonSpeechAndSpeakerDashes() {
        XCTAssertEqual(TranscriptFilter.clean("[noise] Hello (laughs) -- world ! ♪music♪"), "Hello world!")
        XCTAssertEqual(TranscriptFilter.clean("[noise] ♪"), "")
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
}
