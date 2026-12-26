import Foundation

public enum StrengthLevel: Int, Comparable, CaseIterable, Sendable {
    case critical
    case weak
    case fair
    case strong
    case excellent

    public static func < (left: Self, right: Self) -> Bool { left.rawValue < right.rawValue }

    public init(entropyBits: Double) {
        self = switch entropyBits {
        case ..<28: .critical
        case ..<45: .weak
        case ..<65: .fair
        case ..<90: .strong
        default: .excellent
        }
    }
}

public enum StrengthWarning: String, Sendable {
    case tooShort = "TooShort"
    case singleCharacterClass = "SingleCharacterClass"
    case repeatedCharacters = "RepeatedCharacters"
    case sequentialCharacters = "SequentialCharacters"
    case keyboardPattern = "KeyboardPattern"
    case commonPassword = "CommonPassword"
    case containsYear = "ContainsYear"

    fileprivate var penalty: Double {
        switch self {
        case .commonPassword: 40
        case .keyboardPattern: 12
        case .sequentialCharacters: 10
        case .repeatedCharacters: 8
        case .singleCharacterClass: 6
        case .containsYear: 4
        case .tooShort: 0
        }
    }
}

public struct StrengthReport: Equatable, Sendable {
    public let entropyBits: Double
    public let warnings: [StrengthWarning]

    public var level: StrengthLevel { StrengthLevel(entropyBits: entropyBits) }
}

public enum StrengthMeter {
    public static let minimumMasterPasswordLength = 12

    public static func isAcceptableMasterPassword(_ password: String) -> Bool {
        password.utf16.count >= minimumMasterPasswordLength
    }

    public static func evaluate(_ password: String) -> StrengthReport {
        let units = Array(password.utf16)
        guard !units.isEmpty else { return StrengthReport(entropyBits: 0, warnings: [.tooShort]) }
        let lower = password.lowercased()
        let lowerUnits = Array(lower.utf16)

        var warnings = [StrengthWarning]()
        if units.count < minimumMasterPasswordLength { warnings.append(.tooShort) }
        if commonPasswords.contains(lower) { warnings.append(.commonPassword) }
        if hasRun(units, of: 3, stepping: 0) { warnings.append(.repeatedCharacters) }
        if hasRun(lowerUnits, of: 4, stepping: 1) || hasRun(lowerUnits, of: 4, stepping: -1) {
            warnings.append(.sequentialCharacters)
        }
        if keyboardRuns.contains(where: { contains(lowerUnits, $0) }) { warnings.append(.keyboardPattern) }
        if containsYear(units) { warnings.append(.containsYear) }

        let lowercase = units.contains(where: KotlinText.isLowercase)
        let uppercase = units.contains(where: KotlinText.isUppercase)
        let digits = units.contains(where: KotlinText.isDigit)
        let others = units.filter { !KotlinText.isLetter($0) && !KotlinText.isDigit($0) }
        if [lowercase, uppercase, digits, !others.isEmpty].filter({ $0 }).count == 1 { warnings.append(.singleCharacterClass) }

        var pool = 0
        if lowercase { pool += 26 }
        if uppercase { pool += 26 }
        if digits { pool += 10 }
        if others.contains(where: { !KotlinText.isWhitespace($0) }) { pool += 32 }
        if units.contains(where: KotlinText.isWhitespace) { pool += 1 }

        var entropy = 0.0
        if pool > 1 {
            let repetition = min(1, Double(Set(units).count) / Double(units.count) + 0.35)
            entropy = Double(units.count) * (log(Double(pool)) / log(2)) * repetition
        }
        return StrengthReport(entropyBits: max(0, entropy - warnings.reduce(0) { $0 + $1.penalty }), warnings: warnings)
    }

    private static func hasRun(_ units: [UInt16], of length: Int, stepping step: Int) -> Bool {
        var run = 1
        for (previous, current) in zip(units, units.dropFirst()) {
            run = Int(current) - Int(previous) == step ? run + 1 : 1
            if run >= length { return true }
        }
        return false
    }

    private static func contains(_ units: [UInt16], _ slice: [UInt16]) -> Bool {
        guard units.count >= slice.count else { return false }
        return (0...(units.count - slice.count)).contains { units[$0..<($0 + slice.count)].elementsEqual(slice) }
    }

    private static func containsYear(_ units: [UInt16]) -> Bool {
        let digits = UInt16(0x30)...UInt16(0x39)
        return units.indices.dropLast(3).contains { index in
            let century = [units[index], units[index + 1]]
            return (century == [0x31, 0x39] || century == [0x32, 0x30])
                && digits.contains(units[index + 2]) && digits.contains(units[index + 3])
        }
    }

    private static let keyboardRuns: [[UInt16]] = [
        "qwertyuiop", "asdfghjkl", "zxcvbnm", "qwertzuiop", "azertyuiop", "1234567890"
    ].flatMap { row -> [[UInt16]] in
        let units = Array(row.utf16)
        return (0...(units.count - 4)).flatMap { start in
            let slice = Array(units[start..<(start + 4)])
            return [slice, slice.reversed()]
        }
    }

    private static let commonPasswords: Set<String> = [
        "123456", "password", "123456789", "12345678", "12345", "qwerty", "abc123", "111111", "123123",
        "1234567890", "1234567", "qwerty123", "000000", "iloveyou", "password1", "admin", "welcome", "monkey",
        "dragon", "letmein", "football", "baseball", "sunshine", "princess", "master", "shadow", "superman",
        "trustno1", "passw0rd", "qwertyuiop", "asdfghjkl", "zxcvbnm", "654321", "666666", "121212", "azerty",
        "qazwsx", "michael", "jordan", "hunter2", "starwars", "whatever"
    ]
}
