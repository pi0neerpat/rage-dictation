import Foundation
import XCTest
@testable import DictationCore

final class ModelAndUpdateTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testModelSizesAndDeletionFallback() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("ggml-custom.bin")
        try Data(repeating: 0, count: 1234).write(to: base)
        try Data("partial".utf8).write(to: directory.appendingPathComponent("ggml-custom.bin.part"))
        try Data("keep".utf8).write(to: directory.appendingPathComponent("ggml-other.bin"))

        XCTAssertEqual(ModelCatalog.fileSizeBytes(forModelNamed: "ggml-custom", in: directory), 1234)
        XCTAssertEqual(ModelCatalog.fileSizeBytes(forModelNamed: "ggml-custom.bin", in: directory), 1234)
        XCTAssertFalse(ModelCatalog.formattedByteCount(1234).isEmpty)
        XCTAssertEqual(try ModelCatalog.deleteModel(named: "ggml-custom", in: directory), "ggml-other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.path + ".part"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ggml-other.bin").path))
    }

    func testModelDeleteRejectsInvalidNamesAndSymlinkEscapes() throws {
        let directory = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: outside)
        }
        for name in ["", "../outside", "foo/bar", "foo\\bar", ".", "..", "ggml-\0bad"] {
            XCTAssertThrowsError(try ModelCatalog.deleteModel(named: name, in: directory))
            XCTAssertNil(ModelCatalog.fileSizeBytes(forModelNamed: name, in: directory))
        }
        let target = outside.appendingPathComponent("ggml-escape.bin")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("ggml-escape.bin"), withDestinationURL: target)
        XCTAssertNil(ModelCatalog.fileSizeBytes(forModelNamed: "ggml-escape", in: directory))
        XCTAssertThrowsError(try ModelCatalog.deleteModel(named: "ggml-escape", in: directory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))

        let internalTarget = directory.appendingPathComponent("ggml-target.bin")
        try Data("safe".utf8).write(to: internalTarget)
        let link = directory.appendingPathComponent("ggml-link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: internalTarget)
        XCTAssertEqual(ModelCatalog.fileSizeBytes(forModelNamed: "ggml-link", in: directory), 4)
        _ = try ModelCatalog.deleteModel(named: "ggml-link", in: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: internalTarget.path))

        let dangling = directory.appendingPathComponent("ggml-dangling.bin.part")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: outside.appendingPathComponent("absent.bin").path)
        XCTAssertThrowsError(try ModelCatalog.deleteModel(named: "ggml-dangling", in: directory))

        let stale = directory.appendingPathComponent("ggml-stale.bin.part")
        try FileManager.default.createSymbolicLink(atPath: stale.path, withDestinationPath: "missing.bin")
        try ModelCatalog.deleteModel(named: "ggml-stale", in: directory)
        XCTAssertThrowsError(try FileManager.default.destinationOfSymbolicLink(atPath: stale.path))

        let folder = directory.appendingPathComponent("ggml-folder.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        _ = try ModelCatalog.deleteModel(named: "ggml-folder", in: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testModelDeleteFallsBackToDefaultWhenNoDownloadedModelsRemain() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("last model".utf8).write(to: directory.appendingPathComponent("ggml-last.bin"))
        XCTAssertEqual(try ModelCatalog.deleteModel(named: "ggml-last", in: directory), ModelCatalog.defaultModelName)
    }

    func testSemanticVersionParsingAndComparison() {
        XCTAssertEqual(SemanticVersion(parsing: "v1.2.0"), SemanticVersion(parsing: "1.2"))
        XCTAssertEqual(SemanticVersion(parsing: "V1.2.0"), SemanticVersion(parsing: "1.2.0"))
        XCTAssertGreaterThan(SemanticVersion(parsing: "1.2.1")!, SemanticVersion(parsing: "1.2")!)
        XCTAssertLessThan(SemanticVersion(parsing: "1.1.99")!, SemanticVersion(parsing: "1.2")!)
        for version in ["", "1", "1.2.3.4", "-1.2.3", "1.-2.3", "1.2.x"] {
            XCTAssertNil(SemanticVersion(parsing: version))
        }
    }

    func testEvaluateUpdateResponses() throws {
        let release = "https://github.com/pi0neerpat/rage-dictation/releases/tag/v2.0.0"
        let dmg = "https://github.com/pi0neerpat/rage-dictation/releases/download/v2.0.0/Rage.dmg"
        func evaluate(_ tag: String, assets: String = "[]") -> UpdateCheckResult {
            let json = "{\"tag_name\":\"\(tag)\",\"html_url\":\"\(release)\",\"body\":\"Notes\",\"assets\":\(assets)}"
            return UpdateChecker.evaluateResponse(data: Data(json.utf8), statusCode: 200, currentVersion: "1.0.0")
        }

        XCTAssertEqual(evaluate("v2.0.0", assets: "[{\"name\":\"Rage.dmg\",\"browser_download_url\":\"\(dmg)\"}]"),
                       .updateAvailable(latest: "v2.0.0", releaseURL: URL(string: release)!, dmgURL: URL(string: dmg), notes: "Notes"))
        XCTAssertEqual(evaluate("2.0.0"), .updateAvailable(latest: "2.0.0", releaseURL: URL(string: release)!, dmgURL: nil, notes: "Notes"))
        XCTAssertEqual(evaluate("1.0.0"), .upToDate(current: "1.0.0"))
        XCTAssertEqual(evaluate("0.9.0"), .upToDate(current: "1.0.0"))
        XCTAssertEqual(UpdateChecker.evaluateResponse(data: nil, statusCode: 404, currentVersion: "1.0.0"), .noReleasesYet)
        XCTAssertEqual(UpdateChecker.evaluateResponse(data: Data("{".utf8), statusCode: 200, currentVersion: "1.0.0"), .failed("The latest release response was invalid"))
        XCTAssertEqual(UpdateChecker.evaluateResponse(data: nil, statusCode: 500, currentVersion: "1.0.0"), .failed("GitHub API returned HTTP 500"))
    }
}
