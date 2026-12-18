import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(parsing raw: String) {
        let version = raw.first == "v" || raw.first == "V" ? String(raw.dropFirst()) : raw
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = Int(components[0]), let minor = Int(components[1]),
              let patch = components.count == 3 ? Int(components[2]) : 0 else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(latest: String, releaseURL: URL, dmgURL: URL?, notes: String?)
    case noReleasesYet
    case failed(String)
}

public enum UpdateChecker {
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/pi0neerpat/rage-dictation/releases/latest")!

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: URL
        let body: String?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }
    }

    public static func evaluateResponse(data: Data?, statusCode: Int, currentVersion: String) -> UpdateCheckResult {
        guard statusCode != 404 else { return .noReleasesYet }
        guard (200..<300).contains(statusCode) else { return .failed("GitHub API returned HTTP \(statusCode)") }
        guard let data, let release = try? JSONDecoder().decode(Release.self, from: data),
              let latest = SemanticVersion(parsing: release.tagName),
              let current = SemanticVersion(parsing: currentVersion) else {
            return .failed("The latest release response was invalid")
        }
        guard latest > current else { return .upToDate(current: currentVersion) }
        return .updateAvailable(latest: release.tagName, releaseURL: release.htmlURL,
                                dmgURL: (release.assets ?? []).first(where: { $0.name.lowercased().hasSuffix(".dmg") })?.browserDownloadURL,
                                notes: release.body)
    }

    public static func checkForUpdates(currentVersion: String, session: URLSession = .shared,
                                       completion: @escaping (UpdateCheckResult) -> Void) {
        var request = URLRequest(url: latestReleaseAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("RageDictation", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, error in
            let result = error.map { UpdateCheckResult.failed($0.localizedDescription) }
                ?? evaluateResponse(data: data, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                    currentVersion: currentVersion)
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }
}
