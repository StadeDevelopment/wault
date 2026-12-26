import Foundation

enum KotlinText {
    static func precedes(_ left: String, _ right: String) -> Bool {
        left.utf16.lexicographicallyPrecedes(right.utf16)
    }

    static func isWhitespace(_ unit: UInt16) -> Bool {
        if (0x09...0x0d).contains(unit) || (0x1c...0x1f).contains(unit) { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    static func isLetter(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    static func isDigit(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.properties.generalCategory == .decimalNumber
    }

    static func isLowercase(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.properties.isLowercase ?? false
    }

    static func isUppercase(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.properties.isUppercase ?? false
    }

    static func trimmed(_ text: String) -> String {
        let units = Array(text.utf16)
        guard let start = units.firstIndex(where: { !isWhitespace($0) }),
              let end = units.lastIndex(where: { !isWhitespace($0) })
        else { return "" }
        return String(decoding: units[start...end], as: UTF16.self)
    }

    static func isBlank(_ text: String) -> Bool {
        text.utf16.allSatisfy(isWhitespace)
    }

    static func before(_ delimiter: Character, in text: String, missing: String? = nil) -> String {
        guard let index = text.firstIndex(of: delimiter) else { return missing ?? text }
        return String(text[..<index])
    }

    static func after(_ delimiter: Character, in text: String, missing: String? = nil) -> String {
        guard let index = text.firstIndex(of: delimiter) else { return missing ?? text }
        return String(text[text.index(after: index)...])
    }
}

public extension String {
    var isBlank: Bool { KotlinText.isBlank(self) }

    func isBlankOr(_ fallback: String) -> String { isBlank ? fallback : self }
}
