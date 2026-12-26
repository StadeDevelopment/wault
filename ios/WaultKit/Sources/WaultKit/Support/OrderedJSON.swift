import Foundation

indirect enum OrderedJSON {
    case object([(String, OrderedJSON)])
    case array([OrderedJSON])
    case string(String)
    case integer(Int64)
    case boolean(Bool)
    case null

    static func optional(_ value: String?) -> OrderedJSON { value.map(OrderedJSON.string) ?? .null }
    static func optional(_ value: Int?) -> OrderedJSON { value.map { .integer(Int64($0)) } ?? .null }
    static func optional(_ value: Int64?) -> OrderedJSON { value.map(OrderedJSON.integer) ?? .null }
    static func number(_ value: Int) -> OrderedJSON { .integer(Int64(value)) }

    var encoded: Data {
        var output = Data()
        write(to: &output)
        return output
    }

    private func write(to output: inout Data) {
        switch self {
        case .object(let members):
            output.append(0x7b)
            for (index, member) in members.enumerated() {
                if index > 0 { output.append(0x2c) }
                Self.quote(member.0, to: &output)
                output.append(0x3a)
                member.1.write(to: &output)
            }
            output.append(0x7d)
        case .array(let elements):
            output.append(0x5b)
            for (index, element) in elements.enumerated() {
                if index > 0 { output.append(0x2c) }
                element.write(to: &output)
            }
            output.append(0x5d)
        case .string(let text):
            Self.quote(text, to: &output)
        case .integer(let number):
            output.append(contentsOf: String(number).utf8)
        case .boolean(let flag):
            output.append(contentsOf: (flag ? "true" : "false").utf8)
        case .null:
            output.append(contentsOf: "null".utf8)
        }
    }

    private static func quote(_ text: String, to output: inout Data) {
        output.append(0x22)
        for unit in text.utf8 {
            switch unit {
            case 0x22: output.append(contentsOf: "\\\"".utf8)
            case 0x5c: output.append(contentsOf: "\\\\".utf8)
            case 0x08: output.append(contentsOf: "\\b".utf8)
            case 0x09: output.append(contentsOf: "\\t".utf8)
            case 0x0a: output.append(contentsOf: "\\n".utf8)
            case 0x0c: output.append(contentsOf: "\\f".utf8)
            case 0x0d: output.append(contentsOf: "\\r".utf8)
            case 0x00..<0x20:
                let digits = String(unit, radix: 16)
                output.append(contentsOf: ("\\u" + String(repeating: "0", count: 4 - digits.count) + digits).utf8)
            default: output.append(unit)
            }
        }
        output.append(0x22)
    }
}

extension KeyedDecodingContainer {
    func value<Value: Decodable>(_ key: Key, default fallback: Value) throws -> Value {
        contains(key) ? try decode(Value.self, forKey: key) : fallback
    }

    func number(_ key: Key, default fallback: Int) throws -> Int {
        contains(key) ? Int(try decode(Int32.self, forKey: key)) : fallback
    }

    func optionalNumber(_ key: Key) throws -> Int? {
        try decodeIfPresent(Int32.self, forKey: key).map(Int.init)
    }
}
