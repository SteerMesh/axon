import Foundation

/// Strictness checks that `JSONSerialization` skips. It accepts duplicate keys (keeping
/// the first value), a trailing comma (`{"say": "hi",}`) and a byte order mark; the
/// validator, like the agent-side checker, treats all three as invalid. This is a
/// structural scan only: the document is parsed for real afterwards.
enum JSONDuplicateKeys {
    /// True when the document has a duplicate key, a trailing comma or a BOM outside strings.
    static func violation(_ json: String) -> Bool {
        containsDuplicate(json) || hasTrailingCommaOrBOM(json)
    }

    static func hasTrailingCommaOrBOM(_ json: String) -> Bool {
        let bytes = Array(json.utf8)
        var last: UInt8?
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "\""):
                guard let end = stringEnd(bytes, from: index) else { return false }
                last = byte
                index = end + 1
                continue
            case 0x20, 0x09, 0x0A, 0x0D:
                break
            case 0xEF where index + 2 < bytes.count && bytes[index + 1] == 0xBB && bytes[index + 2] == 0xBF:
                return true
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if last == UInt8(ascii: ",") { return true }
                last = byte
            default:
                last = byte
            }
            index += 1
        }
        return false
    }

    static func containsDuplicate(_ json: String) -> Bool {
        let bytes = Array(json.utf8)
        // One entry per open container: nil for arrays, the seen keys for objects.
        var stack: [Set<String>?] = []
        var expectingKey = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "{"):
                stack.append([])
                expectingKey = true
                index += 1
            case UInt8(ascii: "["):
                stack.append(nil)
                expectingKey = false
                index += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if !stack.isEmpty { stack.removeLast() }
                expectingKey = false
                index += 1
            case UInt8(ascii: ","):
                expectingKey = stack.last.map { $0 != nil } ?? false
                index += 1
            case UInt8(ascii: "\""):
                guard let end = stringEnd(bytes, from: index) else { return false }
                if expectingKey, let keys = stack.last, var seen = keys {
                    let token = String(decoding: bytes[index...end], as: UTF8.self)
                    let key = (try? JSONSerialization.jsonObject(with: Data(token.utf8), options: .fragmentsAllowed)) as? String ?? token
                    if seen.contains(key) { return true }
                    seen.insert(key)
                    stack[stack.count - 1] = seen
                    expectingKey = false
                }
                index = end + 1
            default:
                index += 1
            }
        }
        return false
    }

    /// Index of the closing quote of the string starting at `start`.
    private static func stringEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var index = start + 1
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\\"): index += 2
            case UInt8(ascii: "\""): return index
            default: index += 1
            }
        }
        return nil
    }
}
