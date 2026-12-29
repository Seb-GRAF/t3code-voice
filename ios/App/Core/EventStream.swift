import Foundation

/// One event of a server-sent events stream.
struct ServerEvent: Equatable {
    let name: String
    let data: String
}

/// Puts the lines of a server-sent events stream together. A comment line (":") keeps the
/// connection open and says nothing.
struct ServerEventParser {
    private var name = ""
    private var data: [String] = []

    /// The event this line ends, if it ends one.
    mutating func read(_ line: String) -> ServerEvent? {
        if line.isEmpty {
            defer { (name, data) = ("", []) }
            return data.isEmpty ? nil : ServerEvent(name: name, data: data.joined(separator: "\n"))
        }
        if let value = Self.value(of: "event", in: line) { name = value }
        if let value = Self.value(of: "data", in: line) { data.append(value) }
        return nil
    }

    private static func value(of field: String, in line: String) -> String? {
        guard line.hasPrefix("\(field):") else { return nil }
        let value = line.dropFirst(field.count + 1)
        return String(value.first == " " ? value.dropFirst() : value)
    }
}
