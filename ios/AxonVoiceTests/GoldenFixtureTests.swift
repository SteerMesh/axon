import Foundation
import Testing
@testable import AxonVoice

/// Golden replies: every `*.json` in `Fixtures/` is an array of
/// `{ "name", "reply", "valid" }`. The steer-box workspace evals can be dropped in here
/// in the same shape to keep both sides of the contract in step.
@Suite("Golden pa-reply fixtures")
struct GoldenFixtureTests {
    struct Case: Decodable, CustomTestStringConvertible, Sendable {
        var name: String
        var reply: String
        var valid: Bool
        var testDescription: String { name }
    }

    static let cases: [Case] = {
        let bundle = Bundle(for: BundleToken.self)
        let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        return urls.sorted { $0.path < $1.path }.flatMap { url -> [Case] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return (try? JSONDecoder().decode([Case].self, from: data)) ?? []
        }
    }()

    @Test func fixturesAreBundled() { #expect(Self.cases.count >= 10) }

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
