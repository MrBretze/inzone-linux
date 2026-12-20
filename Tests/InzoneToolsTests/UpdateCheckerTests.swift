import Foundation
import XCTest
@testable import InzoneCore
@testable import InzoneToolsCore

final class UpdateCheckerTests: XCTestCase {
    private let channel = ReleaseChannel(repository: "owner/inzone-linux", version: "0.1.0")

    private func release(tag: String = "v0.2.0", body: String = "## Changes\n- Faster setup") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "name": "INZONE Linux \(tag)", "body": body,
            "html_url": "https://github.com/owner/inzone-linux/releases/tag/\(tag)",
            "published_at": "2026-12-21T10:00:00Z",
        ])
    }

    private func check(
        _ data: Data, status: Int = 200, preferences: UpdatePreferences = UpdatePreferences(), force: Bool = false
    ) async throws -> (UpdateCheckResult, [URL]) {
        let requests = Requests()
        let result = try await UpdateChecker.check(channel: channel, preferences: preferences, force: force) { url in
            requests.append(url)
            return (data, status)
        }
        return (result, requests.urls)
    }

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = [URL]()
        var urls: [URL] { lock.withLock { stored } }
        func append(_ url: URL) { lock.withLock { stored.append(url) } }
    }

    func testNewerReleaseIsAvailableWithNotes() async throws {
        let (result, urls) = try await check(release())
        XCTAssertEqual(urls, [URL(string: "https://api.github.com/repos/owner/inzone-linux/releases/latest")!])
        XCTAssertEqual(result.status, .available)
        XCTAssertEqual(result.current, "0.1.0")
        let info = try XCTUnwrap(result.release)
        XCTAssertEqual(info.version, "0.2.0")
        XCTAssertEqual(info.tag, "v0.2.0")
        XCTAssertEqual(info.notes, "## Changes\n- Faster setup")
        XCTAssertEqual(info.url, "https://github.com/owner/inzone-linux/releases/tag/v0.2.0")
    }

    func testSameOrOlderReleaseIsCurrent() async throws {
        do { let status = try await check(release(tag: "v0.1.0")).0.status; XCTAssertEqual(status, .current) }
        do { let status = try await check(release(tag: "0.0.9")).0.status; XCTAssertEqual(status, .current) }
        do { let status = try await check(Data(), status: 404).0.status; XCTAssertEqual(status, .current) }
    }

    func testSkippedVersionIsReportedUnlessForced() async throws {
        let preferences = UpdatePreferences(automatic: true, skipped: "0.2.0")
        do { let status = try await check(release(), preferences: preferences).0.status; XCTAssertEqual(status, .skipped) }
        do { let status = try await check(release(), preferences: preferences, force: true).0.status; XCTAssertEqual(status, .available) }
        do { let status = try await check(release(tag: "v0.3.0"), preferences: preferences).0.status; XCTAssertEqual(status, .available) }
    }

    func testDisabledChecksMakeNoRequestUnlessForced() async throws {
        let preferences = UpdatePreferences(automatic: false)
        let (disabled, urls) = try await check(release(), preferences: preferences)
        XCTAssertEqual(disabled.status, .disabled)
        XCTAssertEqual(urls, [])
        do { let status = try await check(release(), preferences: preferences, force: true).0.status; XCTAssertEqual(status, .available) }
    }

    func testBuildsWithoutChannelNeverCheck() async throws {
        let result = try await UpdateChecker.check(channel: nil, preferences: UpdatePreferences(), force: true) { _ in
            XCTFail("No request expected")
            return (Data(), 200)
        }
        XCTAssertEqual(result.status, .unavailable)
    }

    func testHTTPErrorsAndBadTagsFail() async throws {
        do { _ = try await check(Data(), status: 403); XCTFail("Expected an error") } catch {}
        do { _ = try await check(release(tag: "nightly")); XCTFail("Expected an error") } catch {}
    }

    func testNotesDropImagesHTMLAndForeignLinks() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v0.2.0", "html_url": "https://evil.example/release",
            "body": "<!-- hidden -->\r\n## Changes\r\n![shot](https://example.com/a.png)\r\n- Fix <img src=\"x\"> crash",
        ])
        let info = try UpdateChecker.release(from: data, repository: "owner/inzone-linux")
        XCTAssertEqual(info.notes, "## Changes\n\n- Fix  crash")
        XCTAssertEqual(info.url, "https://github.com/owner/inzone-linux/releases/tag/v0.2.0")
        XCTAssertEqual(info.name, "v0.2.0")

        let long = String(repeating: "a", count: UpdateChecker.notesLimit + 10)
        let trimmed = UpdateChecker.cleanNotes(long, url: info.url)
        XCTAssertTrue(trimmed.hasSuffix("[Read the full notes on GitHub](\(info.url))"))
    }

    func testVersionComparison() {
        XCTAssertEqual(UpdateChecker.compare("0.10.0", "0.9.9"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compare("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compare("0.2.0-rc1", "0.2.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compare("0.1.0+g1234.b20261220", "0.1.1"), .orderedAscending)
    }

    func testReleaseChannelValidation() {
        func parse(_ text: String) -> ReleaseChannel? { ReleaseChannel.parse(Data(text.utf8)) }
        XCTAssertEqual(
            parse(#"{"format": 1, "repository": "MrBretze/inzone-linux", "version": "0.1.0"}"#),
            ReleaseChannel(repository: "MrBretze/inzone-linux", version: "0.1.0")
        )
        XCTAssertNil(parse(#"{"format": 1, "repository": "a/b/c", "version": "0.1.0"}"#))
        XCTAssertNil(parse(#"{"format": 1, "repository": "../x", "version": "0.1.0"}"#))
        XCTAssertNil(parse(#"{"format": 1, "repository": "owner/..", "version": "0.1.0"}"#))
        XCTAssertNil(parse(#"{"format": 2, "repository": "owner/repo", "version": "0.1.0"}"#))
        XCTAssertNil(parse(#"{"format": 1, "repository": "owner/repo", "version": "latest"}"#))
    }

    func testPreferencesRoundTrip() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("inzone-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = InzonePaths(home: home)
        XCTAssertEqual(UpdatePreferences.load(paths: paths), UpdatePreferences())
        try UpdatePreferences(automatic: false, skipped: "0.2.0").save(paths: paths)
        XCTAssertEqual(UpdatePreferences.load(paths: paths), UpdatePreferences(automatic: false, skipped: "0.2.0"))
    }
}
