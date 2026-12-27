import Foundation

/// Edits members and elements of a JSON or JSON5 file in place, so the rest of the user's file keeps its order, spacing, comments, and number formats.
struct JSONText {
    enum Step { case key(String), index(Int) }
    struct Malformed: Error {}

    private(set) var bytes: [UInt8]
    /// Allows comments, trailing commas, single quotes, and keys without quotes.
    private let isJSON5: Bool

    /// The text must already be known to be valid.
    init(_ data: Data, isJSON5: Bool = false) {
        bytes = [UInt8](data)
        self.isJSON5 = isJSON5
    }

    var data: Data { Data(bytes) }

    /// Adds a member to an object or, without a key, an element to an array. It goes last.
    mutating func append(_ value: Any, key: String? = nil, to path: [Step]) throws {
        let node = try find(path)
        var text = try Self.encoded(value)
        if let key { text = try Self.encoded(key) + ": " + text }
        if let last = node.children.last {
            // Follow the spacing before the last item: its own line, or the same one.
            let space = space(before: last.start) ?? " "
            let next = skipSpace(last.end)
            let hasTrailingComma = bytes[next] == UInt8(ascii: ",")
            let (position, isAfterLineComment) = endOfLineComments(from: hasTrailingComma ? next + 1 : last.end)
            text = (isAfterLineComment && !space.contains(where: \.isNewline) ? "\n" : "") + space + text
            bytes.insert(contentsOf: Array((hasTrailingComma ? text + "," : text).utf8), at: position)
            if !hasTrailingComma { bytes.insert(UInt8(ascii: ","), at: last.end) }
        } else {
            var line = node.start
            while line > 0, bytes[line - 1] != 10 { line -= 1 }
            let indent = String(decoding: bytes[line..<node.start].prefix { $0 == 32 || $0 == 9 }, as: UTF8.self)
            // Anything already inside is a comment.
            let inside = bytes[node.start + 1..<node.end - 1]
            let start = (inside.lastIndex { !Self.isSpace($0) } ?? node.start) + 1
            bytes.replaceSubrange(start..<node.end - 1, with: Array("\n\(indent)  \(text)\n\(indent)".utf8))
        }
    }

    /// Removes the item at a path along with its comma.
    mutating func remove(_ path: [Step]) throws {
        guard let step = path.last else { throw Malformed() }
        let node = try find(Array(path.dropLast()))
        guard let index = node.index(of: step) else { throw Malformed() }
        if isJSON5 { return removeKeepingComments(index, of: node) }
        let items = node.children
        if index > 0 { bytes.removeSubrange(items[index - 1].end..<items[index].end) }
        else if items.count > 1 { bytes.removeSubrange(items[0].start..<items[1].start) }
        else { bytes.removeSubrange(node.start + 1..<node.end - 1) }
    }

    /// Whether an object or array has nothing in it, not even a comment.
    func isBlank(_ path: [Step]) throws -> Bool {
        let node = try find(path)
        return bytes[node.start + 1..<node.end - 1].allSatisfy(Self.isSpace)
    }

    private mutating func removeKeepingComments(_ index: Int, of node: Node) {
        let item = node.children[index]
        let previous = index > 0 ? node.children[index - 1].end : node.start + 1
        let next = skipSpace(item.end)
        let hasTrailingComma = bytes[next] == UInt8(ascii: ",")
        let end = hasTrailingComma ? next + 1 : item.end
        var start = item.start
        while Self.isSpace(bytes[start - 1]) { start -= 1 }
        // The rest of its line would become part of a // comment on the line before.
        if isInLineComment(start, from: previous), let rest = bytes[end...].first(where: { $0 != 32 && $0 != 9 }), rest != 10, rest != 13 { start = item.start }
        bytes.removeSubrange(start..<end)
        // It was last, so the comma before it goes too.
        if !hasTrailingComma, index > 0 { bytes.remove(at: skipSpace(previous)) }
    }

    /// Whether text added at a position would become part of a // comment. There can only be spaces, commas, and comments in between.
    private func isInLineComment(_ position: Int, from start: Int) -> Bool {
        var current = start
        while current < position {
            guard let end = endOfComment(at: current) else { current += 1; continue }
            if end == position { return bytes[current + 1] == UInt8(ascii: "/") }
            current = end
        }
        return false
    }

    /// Moves past comments on the same line, which belong to what's before them.
    private func endOfLineComments(from start: Int) -> (position: Int, isAfterLineComment: Bool) {
        var end = start, position = start
        var isLineComment = false
        while position < bytes.count {
            if bytes[position] == 32 || bytes[position] == 9 { position += 1; continue }
            guard let next = endOfComment(at: position) else { break }
            isLineComment = bytes[position + 1] == UInt8(ascii: "/")
            (end, position) = (next, next)
        }
        return (end, isLineComment)
    }

    private struct Item { let key: String?; let start: Int; let value: Int; let end: Int }
    private struct Node {
        let start: Int, end: Int
        let children: [Item]

        func index(of step: Step) -> Int? {
            switch step {
            case .key(let key): children.lastIndex { $0.key == key }
            case .index(let index): children.indices.contains(index) && children[index].key == nil ? index : nil
            }
        }
    }

    private func space(before position: Int) -> String? {
        var start = position
        while start > 0, Self.isSpace(bytes[start - 1]) { start -= 1 }
        return start == position ? nil : String(decoding: bytes[start..<position], as: UTF8.self)
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

    private static func encoded(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    private func find(_ path: [Step]) throws -> Node {
        var position = skipSpace(bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        for step in path {
            let node = try container(at: position)
            guard let index = node.index(of: step) else { throw Malformed() }
            position = node.children[index].value
        }
        return try container(at: position)
    }

    private func skipSpace(_ position: Int) -> Int {
        var position = position
        while position < bytes.count {
            if Self.isSpace(bytes[position]) { position += 1 }
            else if let end = endOfComment(at: position) { position = end }
            else { break }
        }
        return position
    }

    private func endOfComment(at start: Int) -> Int? {
        guard isJSON5, start + 1 < bytes.count, bytes[start] == UInt8(ascii: "/") else { return nil }
        var position = start + 2
        switch bytes[start + 1] {
        case UInt8(ascii: "/"):
            while position < bytes.count, bytes[position] != 10, bytes[position] != 13 { position += 1 }
            return position
        case UInt8(ascii: "*"):
            while position + 1 < bytes.count, bytes[position] != UInt8(ascii: "*") || bytes[position + 1] != UInt8(ascii: "/") { position += 1 }
            return min(position + 2, bytes.count)
        default: return nil
        }
    }

    private func container(at start: Int) throws -> Node {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "{") || bytes[start] == UInt8(ascii: "[") else { throw Malformed() }
        let isObject = bytes[start] == UInt8(ascii: "{")
        let close = UInt8(ascii: isObject ? "}" : "]")
        var children: [Item] = []
        var position = skipSpace(start + 1)
        while position < bytes.count, bytes[position] != close {
            let item = position
            var key: String?
            if isObject {
                let end = try endOfKey(at: position)
                let name = Data(bytes[position..<end])
                key = isQuote(bytes[position]) ? try JSONSerialization.jsonObject(with: name, options: [.fragmentsAllowed, .json5Allowed]) as? String
                    : String(decoding: name, as: UTF8.self)
                position = skipSpace(end)
                guard position < bytes.count, bytes[position] == UInt8(ascii: ":") else { throw Malformed() }
                position = skipSpace(position + 1)
            }
            let end = try endOfValue(at: position)
            children.append(Item(key: key, start: item, value: position, end: end))
            position = skipSpace(end)
            if position < bytes.count, bytes[position] == UInt8(ascii: ",") { position = skipSpace(position + 1) }
        }
        guard position < bytes.count else { throw Malformed() }
        return Node(start: start, end: position + 1, children: children)
    }

    private func isQuote(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "\"") || isJSON5 && byte == UInt8(ascii: "'") }

    private func endOfKey(at start: Int) throws -> Int {
        guard isJSON5, !isQuote(bytes[start]) else { return try endOfValue(at: start) }
        var position = start
        while position < bytes.count, bytes[position] != UInt8(ascii: ":"), !Self.isSpace(bytes[position]), endOfComment(at: position) == nil { position += 1 }
        return position
    }

    private func endOfValue(at start: Int) throws -> Int {
        var position = start
        var depth = 0
        while position < bytes.count {
            if let end = endOfComment(at: position) {
                if depth == 0 { return position }
                position = end
                continue
            }
            switch bytes[position] {
            case let quote where isQuote(quote):
                position += 1
                while position < bytes.count, bytes[position] != quote { position += bytes[position] == UInt8(ascii: "\\") ? 2 : 1 }
                position += 1
                if depth == 0 { return position }
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return position } // The end of a number, true, false, or null.
                depth -= 1
                if depth == 0 { return position + 1 }
            case let byte where depth == 0 && (byte == UInt8(ascii: ",") || Self.isSpace(byte)): return position
            default: break
            }
            position += 1
        }
        guard depth == 0 else { throw Malformed() }
        return position
    }
}

extension JSONText {
    /// Applies edits to the original text. Falls back to rewriting the file if they don't produce exactly the expected result.
    static func edit(_ original: Data?, expecting expected: [String: Any], _ edits: (inout JSONText) throws -> Void) throws -> Data {
        if let original, let current = try? JSONSerialization.jsonObject(with: original) as? [String: Any] {
            if NSDictionary(dictionary: current).isEqual(to: expected) { return original }
            var text = JSONText(original)
            if (try? edits(&text)) != nil, let result = try? JSONSerialization.jsonObject(with: text.data) as? [String: Any],
               NSDictionary(dictionary: result).isEqual(to: expected) { return text.data }
        }
        return try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
