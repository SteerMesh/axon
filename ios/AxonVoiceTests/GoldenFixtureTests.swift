import Foundation
import Testing
@testable import AxonVoice

/// Golden replies: every `*.json` file in `Fixtures/` (bundled as a folder reference, so
/// new files need no project change) is an array of `{ "name", "reply", "valid" }`. The
/// agent side's shared `contract-vectors.json` from steer-box can be dropped in as is.
@Suite("Golden pa-reply fixtures")
struct GoldenFixtureTests {
    struct Case: Decodable, CustomTestStringConvertible, Sendable {
        var name: String
        var reply: String
        var valid: Bool
        var file = ""
        var testDescription: String { "\(file): \(name)" }

        enum CodingKeys: String, CodingKey { case name, reply, valid }
    }

    static let files: [URL] = {
        let bundle = Bundle(for: BundleToken.self)
        let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures") ?? []
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }()

    static let cases: [Case] = files.flatMap { url -> [Case] in
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([Case].self, from: data) else { return [] }
        return decoded.map { var item = $0; item.file = url.lastPathComponent; return item }
    }

    @Test func fixturesAreBundled() {
        #expect(Self.files.map(\.lastPathComponent).contains("pa-reply-golden.json"))
        #expect(Self.cases.count >= 10)
    }

    /// A file that is not a list of cases fails loudly instead of being skipped.
    @Test(arguments: files)
    func everyFixtureFileDecodes(_ url: URL) throws {
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode([Case].self, from: data)
        #expect(!decoded.isEmpty, "\(url.lastPathComponent) has no cases")
    }

    @Test(arguments: cases)
    func fixture(_ item: Case) {
        let parsed = ReplyValidator.parseOrFallback(item.reply)
        if item.valid {
            #expect(parsed != .fallback, "\(item.name) should be valid")
        } else {
            #expect(parsed == .fallback, "\(item.name) should fall back")
        }
    }
}

private final class BundleToken {}
