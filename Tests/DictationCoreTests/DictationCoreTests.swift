import XCTest
import Carbon
@testable import DictationCore

final class DictationCoreTests: XCTestCase {
    func testTranscriptFilterRemovesNonSpeechAndSpeakerDashes() {
        XCTAssertEqual(TranscriptFilter.clean("[noise] Hello (laughs) -- world ! ♪music♪"), "Hello world!")
        XCTAssertEqual(TranscriptFilter.clean("[noise] ♪"), "")
    }

    func testKeyboardMappingUsesKeyCodesAndModifiers() throws {
        let properties = [kTISPropertyInputSourceID: "com.apple.keylayout.US"] as CFDictionary
        let sources = try XCTUnwrap(TISCreateInputSourceList(properties, true)?.takeRetainedValue() as? [TISInputSource])
        let source = try XCTUnwrap(sources.first)
        let layoutProperty = try XCTUnwrap(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
        let layoutData = unsafeBitCast(layoutProperty, to: CFData.self)
        let mapping = KeyboardMapping.build(layoutData: layoutData, keyboardType: 40) // ANSI keyboard hardware type.
        XCTAssertEqual(mapping["a"], KeyboardMapping(keyCode: 0, shift: false, option: false))
        XCTAssertEqual(mapping["A"], KeyboardMapping(keyCode: 0, shift: true, option: false))
        XCTAssertEqual(mapping["!"], KeyboardMapping(keyCode: 18, shift: true, option: false))
        XCTAssertEqual(mapping[" "], KeyboardMapping(keyCode: 49, shift: false, option: false))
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

}
