import XCTest
@testable import LookLeapCore

final class PowerPolicyTests: XCTestCase {
    private func inputs() -> PowerInputs {
        PowerInputs(enabled: true, screenCount: 2, calibrated: true)
    }

    func testCameraRunsOnlyWhenAJumpIsPossible() {
        XCTAssertEqual(PowerPolicy.decide(inputs()), .on)

        var off = inputs()
        off.enabled = false
        XCTAssertEqual(PowerPolicy.decide(off), .off(.switchedOff))

        var laptopOnly = inputs()
        laptopOnly.screenCount = 1
        XCTAssertEqual(PowerPolicy.decide(laptopOnly), .off(.singleScreen))

        var fresh = inputs()
        fresh.calibrated = false
        XCTAssertEqual(PowerPolicy.decide(fresh), .off(.needsCalibration))

        var locked = inputs()
        locked.sessionActive = false
        XCTAssertEqual(PowerPolicy.decide(locked), .off(.locked))
    }

    func testBatteryPauseIsOptIn() {
        var i = inputs()
        i.onBattery = true
        XCTAssertEqual(PowerPolicy.decide(i), .on)
        i.pauseOnBattery = true
        XCTAssertEqual(PowerPolicy.decide(i), .off(.onBattery))
    }

    func testCameraGoesOffWhenTheUserLeavesAndBackOnAtTheFirstKeystroke() {
        var i = inputs()
        i.secondsSinceFace = 90
        i.secondsSinceInput = 80
        XCTAssertEqual(PowerPolicy.decide(i), .off(.nobodyThere))
        i.secondsSinceInput = 0.2
        XCTAssertEqual(PowerPolicy.decide(i), .on)
        // Reading without touching anything, face in view: stays on.
        i.secondsSinceFace = 1
        i.secondsSinceInput = 600
        XCTAssertEqual(PowerPolicy.decide(i), .on)
    }

    func testCalibrationAndPreviewNeedTheCameraEvenWhenSwitchedOff() {
        var i = inputs()
        i.enabled = false
        i.calibrated = false
        i.screenCount = 1
        i.needsLiveVideo = true
        XCTAssertEqual(PowerPolicy.decide(i), .on)
        i.sessionActive = false
        XCTAssertEqual(PowerPolicy.decide(i), .off(.locked), "never while the screen is locked")
    }
}

final class UpdateTests: XCTestCase {
    private let source = UpdateSource(owner: "jatsrahul", repository: "lookleap", assetPrefix: "LookLeap")

    /// After the repository is renamed GitHub lists downloads under the new name.
    func testARenamedRepositoryIsStillTrusted() {
        let source = UpdateSource(owner: "o", repository: "old", assetPrefix: "X", otherNames: ["new"])
        XCTAssertTrue(source.isTrustedDownload("https://github.com/o/old/releases/download/v1/X-1.0.0.zip"))
        XCTAssertTrue(source.isTrustedDownload("https://github.com/o/new/releases/download/v1/X-1.0.0.zip"))
        XCTAssertFalse(source.isTrustedDownload("https://github.com/o/newer/releases/download/v1/X-1.0.0.zip"))
        XCTAssertFalse(source.isTrustedDownload("https://github.com/p/new/releases/download/v1/X-1.0.0.zip"))
        XCTAssertFalse(source.isTrustedDownload("https://github.com/o/new/releases/download/../x.zip"))
        XCTAssertEqual(source.latestReleaseURL, "https://api.github.com/repos/o/old/releases/latest")
    }

    func testVersionsParseAndCompare() {
        XCTAssertEqual(SemanticVersion("v1.2.3"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemanticVersion("2.0"), SemanticVersion(major: 2, minor: 0, patch: 0))
        XCTAssertNil(SemanticVersion("latest"))
        XCTAssertNil(SemanticVersion("1..2"))
        XCTAssertNil(SemanticVersion("1.2.3.4"))
        XCTAssertNil(SemanticVersion("-1.0.0"))
        XCTAssertLessThan(SemanticVersion("1.9.9")!, SemanticVersion("1.10.0")!)
        XCTAssertLessThan(SemanticVersion("1.2.0-beta.1")!, SemanticVersion("1.2.0")!)
        XCTAssertFalse(SemanticVersion("1.2.0")! < SemanticVersion("1.2.0")!)
        XCTAssertEqual(SemanticVersion("1.2.3")!.description, "1.2.3")
    }

    func testOnlyThisRepositorysReleaseDownloadsAreTrusted() {
        XCTAssertTrue(source.isTrustedDownload(
            "https://github.com/jatsrahul/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip"))
        XCTAssertFalse(source.isTrustedDownload(
            "http://github.com/jatsrahul/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip"))
        XCTAssertFalse(source.isTrustedDownload(
            "https://github.com/someone-else/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip"))
        XCTAssertFalse(source.isTrustedDownload(
            "https://github.com.evil.example/jatsrahul/lookleap/releases/download/v1/LookLeap-1.1.0.zip"))
        XCTAssertFalse(source.isTrustedDownload(
            "https://evil.example@github.com/jatsrahul/lookleap/releases/download/v1/x.zip"))
        XCTAssertFalse(source.isTrustedDownload(
            "https://github.com/jatsrahul/lookleap/releases/download/../../../other/repo/x.zip"))
        XCTAssertFalse(source.isTrustedDownload("not a url"))
    }

    func testReadsALatestReleaseAnswer() {
        let json = """
        {"tag_name":"v1.1.0","draft":false,"prerelease":false,"body":"Faster.",
         "html_url":"https://github.com/jatsrahul/lookleap/releases/tag/v1.1.0",
         "assets":[
           {"name":"LookLeap-1.1.0.zip","browser_download_url":"https://github.com/jatsrahul/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip"},
           {"name":"LookLeap-1.1.0.zip.sha256","browser_download_url":"https://github.com/jatsrahul/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip.sha256"},
           {"name":"LookLeap-9.9.9.zip","browser_download_url":"https://evil.example/LookLeap-9.9.9.zip"}
         ]}
        """
        let release = ReleaseInfo.parse(Data(json.utf8), source: source)!
        XCTAssertEqual(release.version, SemanticVersion("1.1.0"))
        XCTAssertEqual(release.archiveURL,
                       "https://github.com/jatsrahul/lookleap/releases/download/v1.1.0/LookLeap-1.1.0.zip")
        XCTAssertNotNil(release.checksumURL)
        XCTAssertEqual(release.notes, "Faster.")
        XCTAssertGreaterThan(release.version, SemanticVersion("1.0.0")!)
    }

    func testIgnoresDraftsPrereleasesAndForeignDownloads() {
        func parse(_ json: String) -> ReleaseInfo? { ReleaseInfo.parse(Data(json.utf8), source: source) }
        XCTAssertNil(parse(#"{"tag_name":"v2.0.0","draft":true,"assets":[]}"#))
        XCTAssertNil(parse(#"{"tag_name":"v2.0.0","prerelease":true,"assets":[]}"#))
        XCTAssertNil(parse(#"{"tag_name":"v2.0.0-rc.1","assets":[]}"#))
        XCTAssertNil(parse(#"{"message":"Not Found"}"#))
        XCTAssertNil(parse("<html>"))
        let foreign = parse("""
        {"tag_name":"v2.0.0","html_url":"https://evil.example/x",
         "assets":[{"name":"LookLeap-2.0.0.zip","browser_download_url":"https://evil.example/LookLeap-2.0.0.zip"}]}
        """)!
        XCTAssertNil(foreign.archiveURL, "a download from anywhere else is not offered")
        XCTAssertEqual(foreign.pageURL, "https://github.com/jatsrahul/lookleap/releases")
    }

    func testChecksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(UpdatePolicy.isDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-90_000), now: now))
        XCTAssertTrue(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(5000), now: now))
    }

    func testChecksumFile() {
        let hash = String(repeating: "ab", count: 32)
        XCTAssertEqual(UpdatePolicy.checksum(fromFile: "\(hash.uppercased())  LookLeap-1.1.0.zip\n"), hash)
        XCTAssertNil(UpdatePolicy.checksum(fromFile: "abc  file.zip"))
        XCTAssertNil(UpdatePolicy.checksum(fromFile: ""))
        XCTAssertNil(UpdatePolicy.checksum(fromFile: String(repeating: "zz", count: 32)))
    }
}
