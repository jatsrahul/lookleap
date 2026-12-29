import Foundation

/// A version such as 1.4.0. Tags may carry a leading "v".
public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int
    /// True for "1.2.0-beta.1" and the like. A pre-release sorts before the
    /// release with the same numbers.
    public var isPrerelease: Bool

    public init(major: Int, minor: Int, patch: Int, isPrerelease: Bool = false) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.isPrerelease = isPrerelease
    }

    public init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        var numbers = s
        var pre = false
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            pre = s[cut] == "-"
            numbers = String(s[..<cut])
        }
        let parts = numbers.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var values: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isNumber && $0.isASCII }),
                  let value = Int(part)
            else { return nil }
            values.append(value)
        }
        while values.count < 3 { values.append(0) }
        self.init(major: values[0], minor: values[1], patch: values[2], isPrerelease: pre)
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (isPrerelease ? "-pre" : "")
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        if a.patch != b.patch { return a.patch < b.patch }
        return a.isPrerelease && !b.isPrerelease
    }
}

/// Where releases are published.
public struct UpdateSource: Equatable, Sendable {
    public var owner: String
    public var repository: String
    /// Release archives are named "<assetPrefix>-<version>.zip".
    public var assetPrefix: String
    /// Other names of the same repository. GitHub forwards an old name to the
    /// new one after a rename, but the downloads it then lists carry the new
    /// name, and an app that does not know it would refuse them.
    public var otherNames: [String]

    public init(owner: String, repository: String, assetPrefix: String, otherNames: [String] = []) {
        self.otherNames = otherNames
        self.owner = owner
        self.repository = repository
        self.assetPrefix = assetPrefix
    }

    var names: [String] { [repository] + otherNames }

    /// The one address the app ever contacts.
    public var latestReleaseURL: String {
        "https://api.github.com/repos/\(owner)/\(repository)/releases/latest"
    }

    public var releasesPageURL: String {
        "https://github.com/\(owner)/\(repository)/releases"
    }

    /// A download is accepted only from this repository's own release
    /// downloads, over HTTPS. Anything else in the release data is ignored.
    public func isTrustedDownload(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url), parts.scheme == "https",
              parts.host == "github.com", parts.user == nil, parts.password == nil,
              parts.port == nil
        else { return false }
        guard !parts.path.contains("..") else { return false }
        return names.contains { parts.path.hasPrefix("/\(owner)/\($0)/releases/download/") }
    }
}

/// The newest release, as far as the app needs to know it.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: SemanticVersion
    public var tag: String
    public var notes: String
    public var pageURL: String
    /// The zipped app, if the release carries one from a trusted address.
    public var archiveURL: String?
    /// A text file with the archive's SHA-256, if the release carries one.
    public var checksumURL: String?

    /// Reads GitHub's answer to "latest release". Returns nil for drafts,
    /// pre-releases and anything that does not look like a release.
    public static func parse(_ data: Data, source: UpdateSource) -> ReleaseInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any],
              let tag = json["tag_name"] as? String,
              let version = SemanticVersion(tag)
        else { return nil }
        if (json["draft"] as? Bool) == true || (json["prerelease"] as? Bool) == true { return nil }
        if version.isPrerelease { return nil }
        var archive: String?
        var checksum: String?
        let wanted = "\(source.assetPrefix)-\(version.major).\(version.minor).\(version.patch).zip"
        for asset in (json["assets"] as? [[String: Any]]) ?? [] {
            guard let name = asset["name"] as? String,
                  let url = asset["browser_download_url"] as? String,
                  source.isTrustedDownload(url)
            else { continue }
            if name == wanted { archive = url }
            if name == wanted + ".sha256" { checksum = url }
        }
        let page = (json["html_url"] as? String).flatMap { url -> String? in
            source.names.contains { url.hasPrefix("https://github.com/\(source.owner)/\($0)/") } ? url : nil
        }
        return ReleaseInfo(
            version: version, tag: tag,
            notes: String(((json["body"] as? String) ?? "").prefix(4000)),
            pageURL: page ?? source.releasesPageURL,
            archiveURL: archive, checksumURL: checksum
        )
    }
}

public enum UpdatePolicy {
    /// At most one automatic check a day.
    public static let interval: TimeInterval = 24 * 60 * 60

    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let last = lastCheck else { return true }
        // A clock that jumped backwards must not silence the check for ever.
        return now.timeIntervalSince(last) >= interval || last > now
    }

    /// The first 64 hexadecimal characters of a ".sha256" file ("<hash>  <name>").
    public static func checksum(fromFile text: String) -> String? {
        let token = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).first
        guard let hex = token.map(String.init)?.lowercased(), hex.count == 64,
              hex.allSatisfy({ $0.isHexDigit })
        else { return nil }
        return hex
    }
}
