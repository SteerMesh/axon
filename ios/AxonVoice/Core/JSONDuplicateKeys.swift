import Foundation

/// Finds duplicate keys in any JSON object of a document. `JSONSerialization` silently
/// keeps the last one, which would let `{"say": "a", "say": "b"}` pass; the validator
/// treats that as invalid. This is a structural scan only: the document is parsed for
/// real afterwards, so malformed input just returns false here.
enum JSONDuplicateKeys {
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
