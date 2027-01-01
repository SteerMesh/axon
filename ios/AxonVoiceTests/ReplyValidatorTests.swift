import Foundation
import Testing
@testable import AxonVoice

/// Wraps a JSON body in the pa-reply fence.
func fence(_ json: String) -> String { "```pa-reply\n\(json)\n```" }

func action(_ kind: String, _ params: String, id: String = "a1", label: String = "Do it") -> String {
    #"{"id": "\#(id)", "kind": "\#(kind)", "label": "\#(label)", "params": \#(params)}"#
}

func reply(actions: [String]) -> String {
    fence(#"{"say": "Okay.", "actions": [\#(actions.joined(separator: ","))]}"#)
}

func invalid(_ raw: String, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(throws: ReplyValidator.Failure.self, sourceLocation: sourceLocation) { try ReplyValidator.validate(raw) }
    #expect(ReplyValidator.parseOrFallback(raw) == .fallback, sourceLocation: sourceLocation)
}

@Suite("pa-reply validator")
struct ReplyValidatorTests {
    // MARK: Fence

    @Test func minimalReply() throws {
        let parsed = try ReplyValidator.validate(fence(#"{"say": "Hi there."}"#))
        #expect(parsed == PAReply(say: "Hi there.", show: nil, actions: []))
    }

    @Test func fullReply() throws {
        let raw = fence(#"""
        {"say": "You have two meetings.", "show": "09:30 Standup\n15:00 Review",
         "actions": [
           {"id": "r1", "kind": "reply", "label": "Tomorrow?", "params": {"text": "And tomorrow?"}},
           {"id": "pr", "kind": "open_pr", "label": "Open #201", "params": {"repo": "SteerMesh/mesh", "number": 201}}
         ]}
        """#)
        let parsed = try ReplyValidator.validate(raw)
        #expect(parsed.show == "09:30 Standup\n15:00 Review")
        #expect(parsed.actions.map(\.id) == ["r1", "pr"])
        #expect(parsed.actions[1].kind == .openPR(repo: "SteerMesh/mesh", number: 201))
    }

    @Test func surroundingWhitespaceAndCRLFAreTolerated() throws {
        let raw = "\n  ```pa-reply\r\n{\"say\": \"Hi.\"}\r\n```  \n"
        #expect(try ReplyValidator.validate(raw).say == "Hi.")
    }

    @Test(arguments: [
        #"{"say": "Hi."}"#,                                              // no fence
        "```json\n{\"say\": \"Hi.\"}\n```",                              // wrong info string
        "```pa-reply extra\n{\"say\": \"Hi.\"}\n```",                    // extra info
        "Sure!\n```pa-reply\n{\"say\": \"Hi.\"}\n```",                   // text before
        "```pa-reply\n{\"say\": \"Hi.\"}\n```\nAnything else?",          // text after
        "```pa-reply\n{\"say\": \"Hi.\"}\n```\n```pa-reply\n{\"say\": \"Again.\"}\n```", // two blocks
        "```pa-reply\n{\"say\": \"Hi.\"}",                               // unterminated
        "```pa-reply\n{\"say\": \"Hi.\"\n```",                           // bad JSON
        "```pa-reply\n[\"say\"]\n```",                                   // not an object
        "",
    ])
    func malformedEnvelope(raw: String) { invalid(raw) }

    // MARK: Root keys

    @Test func unknownRootKeyIsInvalid() {
        invalid(fence(#"{"say": "Hi.", "mood": "happy"}"#))
    }

    @Test(arguments: [
        #"{"show": "only show"}"#,
        #"{"say": ""}"#,
        #"{"say": "   \n\t "}"#,
        #"{"say": 42}"#,
        #"{"say": null}"#,
        #"{"say": "Hi.", "show": null}"#,
        #"{"say": "Hi.", "show": 3}"#,
        #"{"say": "Hi.", "actions": {}}"#,
        #"{"say": "Hi.", "actions": null}"#,
        #"{"say": "Hi.", "actions": ["reply"]}"#,
    ])
    func badRootValues(json: String) { invalid(fence(json)) }

    @Test func sayLengthIsCountedInUTF16() throws {
        // 400 units exactly is fine; an emoji is two UTF-16 units.
        let ok = String(repeating: "a", count: 398) + "😀"
        #expect(ok.utf16.count == 400)
        #expect(try ReplyValidator.validate(fence(#"{"say": "\#(ok)"}"#)).say == ok)

        let over = String(repeating: "a", count: 399) + "😀"   // 399 characters + 1 = 400 characters, 401 units
        #expect(over.count == 400)
        invalid(fence(#"{"say": "\#(over)"}"#))
    }

    @Test func showLimit() throws {
        let ok = String(repeating: "é", count: 600)
        #expect(try ReplyValidator.validate(fence(#"{"say": "Hi.", "show": "\#(ok)"}"#)).show == ok)
        invalid(fence(#"{"say": "Hi.", "show": "\#(ok)x"}"#))
    }

    @Test func emptyShowAndEmptyActionsAreAllowed() throws {
        let parsed = try ReplyValidator.validate(fence(#"{"say": "Hi.", "show": "", "actions": []}"#))
        #expect(parsed.show == "")
        #expect(parsed.actions.isEmpty)
    }

    // MARK: Action envelope

    @Test func atMostFourActions() throws {
        let four = (1...4).map { action("reply", #"{"text": "x"}"#, id: "a\($0)") }
        #expect(try ReplyValidator.validate(reply(actions: four)).actions.count == 4)
        let five = (1...5).map { action("reply", #"{"text": "x"}"#, id: "a\($0)") }
        invalid(reply(actions: five))
    }

    @Test func duplicateIDsAreInvalid() {
        invalid(reply(actions: [action("reply", #"{"text": "x"}"#, id: "same"),
                                action("copy", #"{"text": "y"}"#, id: "same")]))
    }

    @Test(arguments: ["", "UPPER", "has space", "dot.dot", "ümlaut", String(repeating: "a", count: 33)])
    func badIDs(id: String) { invalid(reply(actions: [action("reply", #"{"text": "x"}"#, id: id)])) }

    @Test(arguments: ["a", "a-b_c-9", String(repeating: "z", count: 32)])
    func goodIDs(id: String) throws {
        #expect(try ReplyValidator.validate(reply(actions: [action("reply", #"{"text": "x"}"#, id: id)])).actions[0].id == id)
    }

    @Test func labelRules() throws {
        let forty = String(repeating: "L", count: 40)
        #expect(try ReplyValidator.validate(reply(actions: [action("reply", #"{"text": "x"}"#, label: forty)])).actions[0].label == forty)
        invalid(reply(actions: [action("reply", #"{"text": "x"}"#, label: forty + "L")]))
        invalid(reply(actions: [action("reply", #"{"text": "x"}"#, label: "  ")]))
    }

    @Test(arguments: [
        #"{"id": "a", "kind": "reply", "label": "x", "params": {"text": "x"}, "extra": 1}"#,
        #"{"id": "a", "kind": "reply", "label": "x"}"#,
        #"{"kind": "reply", "label": "x", "params": {"text": "x"}}"#,
        #"{"id": "a", "label": "x", "params": {"text": "x"}}"#,
        #"{"id": 1, "kind": "reply", "label": "x", "params": {"text": "x"}}"#,
        #"{"id": "a", "kind": "reply", "label": "x", "params": "text"}"#,
        #"{"id": "a", "kind": "reply", "label": 5, "params": {"text": "x"}}"#,
        #"{"id": "a", "kind": "shell", "label": "x", "params": {"cmd": "rm"}}"#,
        #"{"id": "a", "kind": "Reply", "label": "x", "params": {"text": "x"}}"#,
    ])
    func badActionEnvelope(json: String) { invalid(reply(actions: [json])) }

    // MARK: Kinds

    @Test func replyKind() throws {
        let parsed = try ReplyValidator.validate(reply(actions: [action("reply", #"{"text": "Check GitHub"}"#)]))
        #expect(parsed.actions[0].kind == .reply(text: "Check GitHub"))
        invalid(reply(actions: [action("reply", #"{"text": "\#(String(repeating: "x", count: 201))"}"#)]))
        invalid(reply(actions: [action("reply", #"{}"#)]))
        invalid(reply(actions: [action("reply", #"{"text": "x", "send": true}"#)]))
        invalid(reply(actions: [action("reply", #"{"text": ""}"#)]))
    }

    @Test func createReminderKind() throws {
        let parsed = try ReplyValidator.validate(reply(actions: [
            action("create_reminder", #"{"title": "Invoice", "due": "2027-01-01T17:00:00-05:00", "notes": "client"}"#),
        ]))
        guard case .createReminder(let title, let due, let notes) = parsed.actions[0].kind else {
            Issue.record("wrong kind"); return
        }
        #expect(title == "Invoice")
        #expect(notes == "client")
        #expect(due == ISO8601Offset.parse("2027-01-01T22:00:00Z"))

        #expect(throws: Never.self) {
            try ReplyValidator.validate(reply(actions: [action("create_reminder", #"{"title": "Just a title"}"#)]))
        }
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "due": "2027-01-01T17:00:00"}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "due": "2027-01-01"}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "due": "tomorrow"}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "due": null}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "\#(String(repeating: "t", count: 121))"}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "notes": "\#(String(repeating: "n", count: 501))"}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"title": "x", "priority": 1}"#)]))
        invalid(reply(actions: [action("create_reminder", #"{"due": "2027-01-01T17:00:00-05:00"}"#)]))
    }

    @Test func createEventKind() throws {
        let parsed = try ReplyValidator.validate(reply(actions: [action("create_event",
            #"{"title": "Lunch", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T13:00:00-05:00", "location": "Cafe"}"#)]))
        guard case .createEvent(_, let start, let end, let location, let notes) = parsed.actions[0].kind else {
            Issue.record("wrong kind"); return
        }
        #expect(end.timeIntervalSince(start) == 3600)
        #expect(location == "Cafe")
        #expect(notes == nil)

        // end must be strictly after start, compared as instants across offsets.
        invalid(reply(actions: [action("create_event",
            #"{"title": "x", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T12:00:00-05:00"}"#)]))
        invalid(reply(actions: [action("create_event",
            #"{"title": "x", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T16:00:00Z"}"#)]))
        #expect(throws: Never.self) {
            try ReplyValidator.validate(reply(actions: [action("create_event",
                #"{"title": "x", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T17:01:00Z"}"#)]))
        }
        invalid(reply(actions: [action("create_event", #"{"title": "x", "start": "2027-01-02T12:00:00-05:00"}"#)]))
        invalid(reply(actions: [action("create_event",
            #"{"title": "x", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T13:00:00-05:00", "location": "\#(String(repeating: "l", count: 121))"}"#)]))
        invalid(reply(actions: [action("create_event",
            #"{"title": "x", "start": "2027-01-02T12:00:00-05:00", "end": "2027-01-02T13:00:00-05:00", "attendees": []}"#)]))
    }

    @Test func composeMessageKind() throws {
        let parsed = try ReplyValidator.validate(reply(actions: [action("compose_message", #"{"to": "Ana", "body": "Running late"}"#)]))
        #expect(parsed.actions[0].kind == .composeMessage(to: "Ana", body: "Running late"))
        invalid(reply(actions: [action("compose_message", #"{"to": "Ana"}"#)]))
        invalid(reply(actions: [action("compose_message", #"{"to": "\#(String(repeating: "a", count: 81))", "body": "x"}"#)]))
        invalid(reply(actions: [action("compose_message", #"{"to": "Ana", "body": "\#(String(repeating: "b", count: 501))"}"#)]))
        invalid(reply(actions: [action("compose_message", #"{"to": "Ana", "body": "x", "send": true}"#)]))
    }

    @Test func callKind() throws {
        #expect(try ReplyValidator.validate(reply(actions: [action("call", #"{"to": "+1 555 0100"}"#)])).actions[0].kind
                == .call(to: "+1 555 0100"))
        invalid(reply(actions: [action("call", #"{"to": 5550100}"#)]))
        invalid(reply(actions: [action("call", #"{"number": "5550100"}"#)]))
    }

    @Test(arguments: [
        "https://github.com/SteerMesh/mesh/pull/1",
        "https://GitHub.com/SteerMesh",
        "https://axon.steermesh.dev/docs",
        "https://www.brainbreaking.com/",
        "https://github.com:443/x",
    ])
    func allowedURLs(url: String) throws {
        let parsed = try ReplyValidator.validate(reply(actions: [action("open_url", #"{"url": "\#(url)"}"#)]))
        guard case .openURL(let opened) = parsed.actions[0].kind else { Issue.record("wrong kind"); return }
        // What opens is rebuilt from the checked, lowercased host.
        #expect(opened.host() == opened.host()?.lowercased())
        #expect(opened.port == nil)
    }

    @Test func urlIsCanonical() {
        #expect(ReplyValidator.allowedURL("https://GitHub.com:443/SteerMesh?tab=prs")?.absoluteString
                == "https://github.com/SteerMesh?tab=prs")
        #expect(ReplyValidator.allowedURL("https://\(String(repeating: "a", count: 63)).steermesh.dev/") != nil)
    }

    @Test func duplicateKeysAreInvalid() {
        invalid(fence(#"{"say": "Hi.", "say": "Bye."}"#))
        invalid(fence(#"{"say": "Hi.", "s\u0061y": "Bye."}"#))
        invalid(reply(actions: [#"{"id": "a", "kind": "reply", "label": "x", "params": {"text": "x", "text": "y"}}"#]))
        invalid(reply(actions: [#"{"id": "a", "id": "b", "kind": "reply", "label": "x", "params": {"text": "x"}}"#]))
        // The same key in different objects, and key-like string values, are fine.
        #expect(throws: Never.self) {
            try ReplyValidator.validate(reply(actions: [
                action("reply", #"{"text": "say"}"#, id: "a"),
                action("copy", #"{"text": "text"}"#, id: "b"),
            ]))
        }
        #expect(JSONDuplicateKeys.containsDuplicate(#"{"a": {"a": 1}, "b": [{"a": 1}, {"a": 2}]}"#) == false)
        #expect(JSONDuplicateKeys.containsDuplicate(#"{"a": "x\"y", "b": 1, "a": 2}"#) == true)
    }

    @Test func trailingCommasAndBOMAreInvalid() {
        invalid(fence(#"{"say": "hi",}"#))
        invalid(fence(#"{"say": "hi", "actions": [],}"#))
        invalid(reply(actions: [#"{"id": "a", "kind": "reply", "label": "x", "params": {"text": "x",}}"#]))
        invalid(fence("\u{FEFF}{\"say\": \"hi\"}"))
        invalid("\u{FEFF}" + fence(#"{"say": "hi"}"#))
        invalid("\n \u{FEFF}" + fence(#"{"say": "hi"}"#))
        // Commas and BOMs inside strings are just text.
        #expect((try? ReplyValidator.validate(fence(#"{"say": "a,} b,]"}"#)))?.say == "a,} b,]")
        #expect((try? ReplyValidator.validate(fence("{\"say\": \"x\u{FEFF}y\"}")))?.say == "x\u{FEFF}y")
    }

    @Test func eventDurationIsBounded() throws {
        #expect(throws: Never.self) {
            try ReplyValidator.validate(reply(actions: [action("create_event",
                #"{"title": "Trip", "start": "2027-01-01T00:00:00Z", "end": "2027-02-01T00:00:00Z"}"#)]))
        }
        invalid(reply(actions: [action("create_event",
            #"{"title": "Trip", "start": "2027-01-01T00:00:00Z", "end": "2027-02-01T00:00:01Z"}"#)]))
    }

    @Test(arguments: [
        "http://github.com/SteerMesh",
        "https://gist.github.com/x",
        "https://github.com.evil.example/x",
        "https://evilgithub.com/",
        "https://steermesh.dev/",
        "https://a.b.steermesh.dev/",
        "https://brainbreaking.com/",
        "https://user:pass@github.com/",
        "https://github.com:8443/",
        "javascript:alert(1)",
        "github.com/SteerMesh",
        "https://git hub.com/",
        "https://github.com\\@evil.example/",
        "ftp://github.com/",
        "https://github.com./SteerMesh",              // trailing dot
        "https://gíthub.com/",                         // IDN
        "https://xn--gthub-cta.com/",                  // punycode
        "https://xn--a.steermesh.dev/",
        "https://git%68ub.com/",                       // percent-encoded host
        "https://github%2Ecom/",
        "https://-docs.steermesh.dev/",                // leading hyphen
        "https://docs-.steermesh.dev/",
        "https://\(String(repeating: "a", count: 64)).steermesh.dev/",
        "https://docs.steermesh.dev./",
        "https://github.com/ünïcode",
        "https://github.com/a b",
    ])
    func disallowedURLs(url: String) {
        invalid(reply(actions: [action("open_url", #"{"url": "\#(url)"}"#)]))
    }

    @Test func openPRKind() throws {
        let parsed = try ReplyValidator.validate(reply(actions: [action("open_pr", #"{"repo": "BrainBreaking/bb-site", "number": 42}"#)]))
        #expect(parsed.actions[0].kind == .openPR(repo: "BrainBreaking/bb-site", number: 42))
        #expect(PAAction.Kind.pullRequestURL(repo: "BrainBreaking/bb-site", number: 42)?.absoluteString
                == "https://github.com/BrainBreaking/bb-site/pull/42")
    }

    @Test(arguments: [
        #"{"repo": "SteerMesh/mesh", "number": "201"}"#,
        #"{"repo": "SteerMesh/mesh", "number": 201.5}"#,
        #"{"repo": "SteerMesh/mesh", "number": 201.0}"#,
        #"{"repo": "SteerMesh/mesh", "number": true}"#,
        #"{"repo": "SteerMesh/mesh", "number": 0}"#,
        #"{"repo": "SteerMesh/mesh", "number": -3}"#,
        #"{"repo": "SteerMesh/mesh"}"#,
        #"{"repo": "other/mesh", "number": 1}"#,
        #"{"repo": "steermesh/mesh", "number": 1}"#,
        #"{"repo": "SteerMesh/mesh/extra", "number": 1}"#,
        #"{"repo": "SteerMesh/..", "number": 1}"#,
        #"{"repo": "SteerMesh/", "number": 1}"#,
        #"{"repo": "SteerMesh/mesh", "number": 1, "title": "x"}"#,
    ])
    func badOpenPR(params: String) { invalid(reply(actions: [action("open_pr", params)])) }

    @Test func openPRNumberUpperBound() throws {
        #expect(throws: Never.self) {
            try ReplyValidator.validate(reply(actions: [action("open_pr", #"{"repo": "SteerMesh/mesh", "number": 2147483647}"#)]))
        }
        invalid(reply(actions: [action("open_pr", #"{"repo": "SteerMesh/mesh", "number": 2147483648}"#)]))
    }

    @Test func copyKind() throws {
        #expect(try ReplyValidator.validate(reply(actions: [action("copy", #"{"text": "abc"}"#)])).actions[0].kind == .copy(text: "abc"))
        invalid(reply(actions: [action("copy", #"{"text": "\#(String(repeating: "c", count: 501))"}"#)]))
    }

    @Test func oneBadActionInvalidatesTheWholeReply() {
        invalid(reply(actions: [action("reply", #"{"text": "fine"}"#, id: "ok"),
                                action("open_url", #"{"url": "https://evil.example"}"#, id: "bad")]))
    }

    @Test func fallbackSentenceIsTheContractOne() {
        #expect(PAReply.fallback.say == "Sorry, I didn't get that. Try again.")
        #expect(PAReply.fallback.actions.isEmpty)
        #expect(PAReply.fallback.show == nil)
    }
}

@Suite("ISO 8601 with offset")
struct ISO8601OffsetTests {
    @Test(arguments: [
        "2027-01-01T14:05:00-05:00", "2027-01-01T14:05-05:00", "2027-01-01T19:05:00Z",
        "2027-01-01T19:05:00.250Z", "2027-02-28T23:59:59+14:00", "2028-02-29T00:00:00+00:00",
    ])
    func valid(text: String) { #expect(ISO8601Offset.parse(text) != nil) }

    @Test(arguments: [
        "2027-01-01T14:05:00", "2027-01-01", "2027-01-01 14:05:00-05:00", "2027-02-30T10:00:00Z",
        "2027-13-01T10:00:00Z", "2027-01-01T24:00:00Z", "2027-01-01T10:60:00Z", "2027-01-01T10:00:00+0500",
        "2027-01-01T10:00:00z", "27-01-01T10:00:00Z", "2027-02-29T00:00:00Z", " 2027-01-01T10:00:00Z",
        "1999-12-31T23:59:59Z", "2101-01-01T00:00:00Z", "0001-01-01T00:00:00Z",
    ])
    func invalid(text: String) { #expect(ISO8601Offset.parse(text) == nil) }

    @Test func offsetsAreApplied() {
        #expect(ISO8601Offset.parse("2027-01-01T14:05:00-05:00") == ISO8601Offset.parse("2027-01-01T19:05:00Z"))
        #expect(ISO8601Offset.parse("2027-01-01T14:05:00+05:30") == ISO8601Offset.parse("2027-01-01T08:35:00Z"))
    }
}
