import AppKit
import CryptoKit
import Foundation
import LookLeapCore

/// Checks GitHub for a newer release and installs it in place.
///
/// This is the only code in the app that uses the network. A check is one
/// request for the repository's public "latest release" record; it carries no
/// identifier, cookie or version. An install downloads the release archive and
/// its checksum from the same repository, verifies both, and swaps the app.
public final class Updater {
    public enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case installing(String)
        case failed(String)
    }

    public struct Failure: Error {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    public private(set) var state: State = .idle {
        didSet { onChange?() }
    }
    public var onChange: (() -> Void)?

    private let source: UpdateSource
    private let current: SemanticVersion
    private let session: URLSession
    private static let lastCheckKey = "lastUpdateCheck"
    /// Nothing LookLeap ships is anywhere near this size.
    static let maxDownloadBytes = 200 * 1024 * 1024

    public init(source: UpdateSource = AppInfo.updates, current: SemanticVersion = AppInfo.version) {
        self.source = source
        self.current = current
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.httpAdditionalHeaders = [
            "User-Agent": AppInfo.name,
            "Accept": "application/vnd.github+json",
        ]
        session = URLSession(configuration: configuration)
    }

    public var lastCheck: Date? {
        UserDefaults.standard.object(forKey: Updater.lastCheckKey) as? Date
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    /// Asks GitHub for the latest release.
    public func check() {
        guard !isBusy, let url = URL(string: source.latestReleaseURL) else { return }
        state = .checking
        session.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                UserDefaults.standard.set(Date(), forKey: Updater.lastCheckKey)
                guard error == nil, let http = response as? HTTPURLResponse, let data = data else {
                    self.state = .failed("GitHub could not be reached.")
                    return
                }
                if http.statusCode == 404 {
                    self.state = .failed("No published release found (a private repository cannot be checked).")
                    return
                }
                guard http.statusCode == 200, let release = ReleaseInfo.parse(data, source: self.source) else {
                    self.state = .failed("GitHub's answer could not be read (status \(http.statusCode)).")
                    return
                }
                self.state = release.version > self.current ? .available(release) : .upToDate
            }
        }.resume()
    }

    /// Downloads, verifies and installs `release`, then restarts the app.
    public func install(_ release: ReleaseInfo) {
        guard !isBusy else { return }
        guard let archive = release.archiveURL, let checksum = release.checksumURL else {
            state = .failed("This release has no installable download. Open the releases page instead.")
            return
        }
        state = .installing("Downloading \(release.version)…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let result = self.performInstall(release: release, archive: archive, checksum: checksum)
            DispatchQueue.main.async {
                switch result {
                case .success(let app):
                    self.state = .installing("Restarting…")
                    Updater.relaunch(app)
                case .failure(let failure):
                    self.state = .failed(failure.message)
                }
            }
        }
    }

    // MARK: Steps

    private func fetch(_ address: String) -> Result<Data, Failure> {
        guard source.isTrustedDownload(address), let url = URL(string: address) else {
            return .failure(Failure("The download address is not this project's release page."))
        }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        session.dataTask(with: url) { data, response, error in
            defer { done.signal() }
            guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data
            else {
                box.value = .failure(Failure("The download failed."))
                return
            }
            // GitHub hands release files to its own file servers. Nowhere else is accepted.
            let host = http.url?.host ?? ""
            guard http.url?.scheme == "https",
                  host == "github.com" || host.hasSuffix(".githubusercontent.com")
            else {
                box.value = .failure(Failure("The download was redirected somewhere unexpected."))
                return
            }
            guard data.count <= Updater.maxDownloadBytes else {
                box.value = .failure(Failure("The download is far larger than expected."))
                return
            }
            box.value = .success(data)
        }.resume()
        done.wait()
        return box.value
    }

    /// Carries a download's outcome out of its completion handler.
    private final class ResultBox {
        var value: Result<Data, Failure> = .failure(Failure("The download did not finish."))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    /// Checks that `app` is LookLeap at exactly `version`.
    static func validateBundle(at app: URL, version: SemanticVersion) -> Failure? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) else {
            return Failure("The download is not an app.")
        }
        guard (info["CFBundleIdentifier"] as? String) == AppInfo.bundleID else {
            return Failure("The download is not LookLeap.")
        }
        guard let text = info["CFBundleShortVersionString"] as? String,
              let found = SemanticVersion(text), found == version
        else {
            return Failure("The download is not the version the release claims.")
        }
        guard let executable = info["CFBundleExecutable"] as? String,
              FileManager.default.isExecutableFile(
                  atPath: app.appendingPathComponent("Contents/MacOS/\(executable)").path)
        else {
            return Failure("The downloaded app is incomplete.")
        }
        return nil
    }

    private func performInstall(release: ReleaseInfo, archive: String, checksum: String) -> Result<URL, Failure> {
        let files = FileManager.default
        let currentApp = Bundle.main.bundleURL
        guard currentApp.pathExtension == "app" else {
            return .failure(Failure("LookLeap is not running from an app bundle, so it cannot replace itself."))
        }
        let parent = currentApp.deletingLastPathComponent()
        guard files.isWritableFile(atPath: parent.path) else {
            return .failure(Failure("LookLeap cannot write to \(parent.path). Move it to your Applications folder."))
        }

        guard case .success(let checksumData) = fetch(checksum),
              let expected = UpdatePolicy.checksum(fromFile: String(decoding: checksumData, as: UTF8.self))
        else { return .failure(Failure("The release's checksum could not be read.")) }
        let zip: Data
        switch fetch(archive) {
        case .success(let data): zip = data
        case .failure(let failure): return .failure(failure)
        }
        guard Updater.sha256Hex(zip) == expected else {
            return .failure(Failure("The download does not match its checksum. Nothing was installed."))
        }

        let work = files.temporaryDirectory.appendingPathComponent("LookLeap-update-\(UUID().uuidString)")
        defer { try? files.removeItem(at: work) }
        let zipFile = work.appendingPathComponent("update.zip")
        let unpacked = work.appendingPathComponent("unpacked")
        do {
            try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
            try zip.write(to: zipFile)
        } catch {
            return .failure(Failure("The download could not be saved."))
        }
        guard Updater.run("/usr/bin/ditto", ["-x", "-k", zipFile.path, unpacked.path]) == 0 else {
            return .failure(Failure("The download could not be unpacked."))
        }
        let newApp = unpacked.appendingPathComponent("\(AppInfo.name).app")
        if let failure = Updater.validateBundle(at: newApp, version: release.version) {
            return .failure(failure)
        }
        guard Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path]) == 0 else {
            return .failure(Failure("The downloaded app's signature is damaged. Nothing was installed."))
        }

        // Put the new app next to the old one first, then swap in one step.
        let staged = parent.appendingPathComponent(".\(AppInfo.name)-\(UUID().uuidString).app")
        do {
            try files.copyItem(at: newApp, to: staged)
            // Keep the identity macOS knows LookLeap by, so permissions carry
            // over. If that is not possible the download's own signature stays.
            if !Updater.signWithLocalIdentity(staged) {
                try? files.removeItem(at: staged)
                try files.copyItem(at: newApp, to: staged)
            }
            _ = try files.replaceItemAt(currentApp, withItemAt: staged)
        } catch {
            try? files.removeItem(at: staged)
            return .failure(Failure("The new version could not be put in place: \(error.localizedDescription)"))
        }
        return .success(currentApp)
    }

    /// Signs `app` with the identity that install.sh created on this Mac
    /// (scripts/local-signing.sh). Returns false when this Mac has none or
    /// the signing fails; the caller then keeps the download as it came.
    static func signWithLocalIdentity(_ app: URL) -> Bool {
        let keychain = NSHomeDirectory() + "/Library/Keychains/lookleap-signing.keychain-db"
        let passwordFile = AppInfo.stateFileURL.deletingLastPathComponent()
            .appendingPathComponent("signing.password")
        guard FileManager.default.fileExists(atPath: keychain),
              let stored = try? String(contentsOf: passwordFile, encoding: .utf8)
        else { return false }
        // The password guards nothing but this one self-made certificate.
        let password = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        guard run("/usr/bin/security", ["unlock-keychain", "-p", password, keychain]) == 0 else { return false }
        let signed = run("/usr/bin/codesign", [
            "--force", "--sign", "LookLeap Local Signing", "--keychain", keychain,
            "--identifier", AppInfo.bundleID, app.path,
        ]) == 0
        return signed && run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) == 0
    }

    private static func relaunch(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is passed as an argument, never pasted into the script.
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
