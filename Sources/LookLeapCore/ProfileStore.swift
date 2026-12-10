import Foundation

/// Everything LookLeap keeps on disk: the settings and one calibration per
/// (camera, display arrangement). One small JSON file, no database.
public struct StoredState: Codable, Equatable, Sendable {
    public var settings: LookLeapSettings
    public var profiles: [String: CalibrationProfile]

    public init(settings: LookLeapSettings = LookLeapSettings(), profiles: [String: CalibrationProfile] = [:]) {
        self.settings = settings
        self.profiles = profiles
    }

    private enum CodingKeys: String, CodingKey { case settings, profiles }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = (try? c.decodeIfPresent(LookLeapSettings.self, forKey: .settings)) ?? LookLeapSettings()
        profiles = (try? c.decodeIfPresent([String: CalibrationProfile].self, forKey: .profiles)) ?? [:]
    }

    public func profile(layoutSignature: String, cameraID: String) -> CalibrationProfile? {
        profiles[CalibrationProfile.key(layoutSignature: layoutSignature, cameraID: cameraID)]
    }

    public mutating func save(_ profile: CalibrationProfile) {
        profiles[profile.key] = profile
    }
}

/// Reads and writes `StoredState`. A missing or damaged file yields the
/// defaults instead of an error: the app must always start.
public struct StateFile: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> StoredState {
        guard let data = try? Data(contentsOf: url) else { return StoredState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(StoredState.self, from: data)) ?? StoredState()
    }

    public func save(_ state: StoredState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}
