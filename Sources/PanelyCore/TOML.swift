import Foundation

/// Minimal TOML subset: `[section]` headers and `key = "string" | true | false | 123` lines.
public enum TOML {
    public enum Value: Equatable, Sendable {
        case string(String)
        case bool(Bool)
        case int(Int)
        case double(Double)
    }

    /// section name -> key -> value. Keys before any header live in the "" section.
    public typealias Table = [String: [String: Value]]

    public static func parse(_ text: String) -> Table {
        var table: Table = [:]
        var section = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                section = line[line.index(after: line.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let rest = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let value = parseValue(rest), !key.isEmpty {
                table[section, default: [:]][key] = value
            }
        }
        return table
    }

    private static func parseValue(_ s: String) -> Value? {
        if s.hasPrefix("\"") {
            var out = ""
            var escaped = false
            for ch in s.dropFirst() {
                if escaped {
                    out.append(ch == "n" ? "\n" : ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    return .string(out)
                } else {
                    out.append(ch)
                }
            }
            return nil
        }
        let bare = (s.firstIndex(of: "#").map { String(s[..<$0]) } ?? s).trimmingCharacters(in: .whitespaces)
        if bare == "true" { return .bool(true) }
        if bare == "false" { return .bool(false) }
        if let i = Int(bare) { return .int(i) }
        if bare.contains("."), let d = Double(bare) { return .double(d) }
        return nil
    }

    public static func quote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}
