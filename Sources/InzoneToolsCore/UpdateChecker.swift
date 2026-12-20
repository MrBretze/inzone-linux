import Foundation
import FoundationNetworking
import InzoneCore

/// The GitHub repository that publishes releases of this build, written at build time to
/// share/inzone-linux/release.json (CMake option INZONE_RELEASE_REPOSITORY). Builds without
/// the file never look for updates.
public struct ReleaseChannel: Equatable, Sendable {
    public let repository: String
    public let version: String

    public static func file(executable: URL) -> URL {
        executable.standardizedFileURL.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("share/inzone-linux/release.json")
    }

    public static func load(executable: URL) -> ReleaseChannel? {
        guard let data = try? Data(contentsOf: file(executable: executable)) else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> ReleaseChannel? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? Int == 1,
              let repository = object["repository"] as? String, isRepository(repository),
              let version = object["version"] as? String, UpdateChecker.isVersion(version) else { return nil }
        return ReleaseChannel(repository: repository, version: version)
    }

    static func isRepository(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil
            && !text.hasSuffix("/.") && !text.hasSuffix("/..")
    }
}

/// A published GitHub release, reduced to what the update window shows.
public struct ReleaseInfo: Codable, Equatable, Sendable {
    public let version: String
    public let tag: String
    public let name: String
    public let url: String
    public let notes: String
    public let published: String
}

/// Desktop-user choices about update checks, kept in ~/.config/inzone-h9-ii/updates.json.
public struct UpdatePreferences: Codable, Equatable, Sendable {
    public var automatic: Bool
    public var skipped: String?

    public init(automatic: Bool = true, skipped: String? = nil) {
        self.automatic = automatic
        self.skipped = skipped
    }

    public static func file(paths: InzonePaths) -> URL {
        paths.configDirectory.appendingPathComponent("updates.json")
    }

    public static func load(paths: InzonePaths) -> UpdatePreferences {
        guard let data = try? Data(contentsOf: file(paths: paths)),
              let value = try? JSONDecoder().decode(UpdatePreferences.self, from: data) else { return UpdatePreferences() }
        return value
    }

    public func save(paths: InzonePaths) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(try encoder.encode(self) + Data("\n".utf8), to: Self.file(paths: paths), permissions: 0o644)
    }
}

public enum UpdateCheckStatus: String, Codable, Sendable {
    /// The build names no release repository.
    case unavailable
    /// Automatic checks are turned off and the check was not forced.
    case disabled
    case current
    /// A newer release exists, but the user chose to skip that version.
    case skipped
    case available
}

/// What `inzone-tools check-update` prints for the desktop application.
public struct UpdateCheckResult: Codable, Equatable, Sendable {
    public let status: UpdateCheckStatus
    public let current: String?
    public let repository: String?
    public let automatic: Bool
    public let release: ReleaseInfo?
}

public enum UpdateChecker {
    /// Largest release-notes text kept; longer notes end with a link to the release page.
    static let notesLimit = 20_000

    public static func check(
        channel: ReleaseChannel?, preferences: UpdatePreferences, force: Bool,
        fetch: @Sendable (URL) async throws -> (Data, Int)
    ) async throws -> UpdateCheckResult {
        guard let channel else {
            return UpdateCheckResult(status: .unavailable, current: nil, repository: nil, automatic: preferences.automatic, release: nil)
        }
        func result(_ status: UpdateCheckStatus, _ release: ReleaseInfo?) -> UpdateCheckResult {
            UpdateCheckResult(
                status: status, current: channel.version, repository: channel.repository,
                automatic: preferences.automatic, release: release
            )
        }
        guard preferences.automatic || force else { return result(.disabled, nil) }
        let url = URL(string: "https://api.github.com/repos/\(channel.repository)/releases/latest")!
        let (data, status) = try await fetch(url)
        // A repository without a published release answers 404.
        if status == 404 { return result(.current, nil) }
        guard status == 200 else {
            throw InzoneError.message("GitHub answered HTTP \(status) while looking for INZONE releases.")
        }
        let release = try release(from: data, repository: channel.repository)
        guard compare(release.version, channel.version) == .orderedDescending else { return result(.current, release) }
        if !force, preferences.skipped == release.version { return result(.skipped, release) }
        return result(.available, release)
    }

    /// Downloads the latest release description from the GitHub API.
    public static func fetch(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("inzone-linux-update-check", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: InzoneError.message(
                        "Cannot reach GitHub to look for INZONE releases: \(error.localizedDescription)"
                    ))
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                continuation.resume(returning: (data ?? Data(), status))
            }.resume()
        }
    }

    static func release(from data: Data, repository: String) throws -> ReleaseInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String else {
            throw InzoneError.message("GitHub returned a release without a tag.")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard isVersion(version) else {
            throw InzoneError.message("The latest release tag is not a version number.")
        }
        let page = "https://github.com/\(repository)/releases/tag/\(tag)"
        let reported = object["html_url"] as? String ?? page
        // Only ever open the repository's own release page.
        let url = reported.hasPrefix("https://github.com/\(repository)/releases/") ? reported : page
        let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
        return ReleaseInfo(
            version: version, tag: tag, name: String(name.prefix(200)), url: url,
            notes: cleanNotes(object["body"] as? String ?? "", url: url),
            published: object["published_at"] as? String ?? ""
        )
    }

    /// Release notes are Markdown shown by Qt; drop images and HTML so the window loads nothing remote.
    static func cleanNotes(_ text: String, url: String) -> String {
        var notes = text.replacingOccurrences(of: "\r\n", with: "\n")
        for pattern in [#"<!--[\s\S]*?-->"#, #"!\[[^\]]*\]\([^)]*\)"#, #"<[^>\n]+>"#] {
            notes = notes.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > notesLimit {
            notes = String(notes.prefix(notesLimit)) + "\n\n… [Read the full notes on GitHub](\(url))"
        }
        return notes
    }

    public static func isVersion(_ text: String) -> Bool {
        text.range(of: #"^[0-9]+(\.[0-9]+){0,3}([-+][0-9A-Za-z.-]{1,40})?$"#, options: .regularExpression) != nil
    }

    /// Compares the numeric parts of two versions; a suffix after `-` or `+` is ignored.
    static func compare(_ first: String, _ second: String) -> ComparisonResult {
        func parts(_ value: String) -> [Int] {
            let core = value.split(whereSeparator: { $0 == "-" || $0 == "+" }).first ?? ""
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let left = parts(first), right = parts(second)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
