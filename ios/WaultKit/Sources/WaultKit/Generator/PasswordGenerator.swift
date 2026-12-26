import Foundation

public struct PasswordRecipe: Equatable, Sendable {
    public var length = 20
    public var lowercase = true
    public var uppercase = true
    public var digits = true
    public var symbols = true
    public var excludeAmbiguous = false
    public var minimumDigits = 1
    public var minimumSymbols = 1

    public init() {}

    var alphabet: [Character] {
        [(lowercase, CharacterPool.lowercase), (uppercase, .uppercase), (digits, .digits), (symbols, .symbols)]
            .filter(\.0)
            .flatMap { characters($0.1) }
    }

    fileprivate func characters(_ pool: CharacterPool) -> [Character] {
        pool.rawValue.filter { !excludeAmbiguous || !"Il1O0o".contains($0) }
    }

    public var isUsable: Bool { !alphabet.isEmpty && length > 0 }

    public var entropyBits: Double {
        alphabet.count > 1 ? Double(length) * log(Double(alphabet.count)) / log(2) : 0
    }
}

public struct PassphraseRecipe: Equatable, Sendable {
    public var words = 10
    public var separator = "-"
    public var capitalize = false
    public var includeNumber = false

    public init() {}

    public var entropyBits: Double {
        Double(words) * log(Double(Wordlist.standard.count)) / log(2) + (includeNumber ? log(10) / log(2) : 0)
    }
}

fileprivate enum CharacterPool: String {
    case lowercase = "abcdefghijklmnopqrstuvwxyz"
    case uppercase = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    case digits = "0123456789"
    case symbols = "!@#$%^&*()-_=+[]{};:,.?/"
}

public struct PasswordGenerator: Sendable {
    private let crypto: WaultCrypto

    public init(crypto: WaultCrypto = WaultCrypto()) {
        self.crypto = crypto
    }

    public func password(_ recipe: PasswordRecipe) throws -> String? {
        guard recipe.isUsable else { return nil }
        let alphabet = recipe.alphabet
        var characters = [Character]()
        if recipe.lowercase { characters.append(try pick(recipe.characters(.lowercase))) }
        if recipe.uppercase { characters.append(try pick(recipe.characters(.uppercase))) }
        if recipe.digits {
            for _ in 0..<recipe.minimumDigits { characters.append(try pick(recipe.characters(.digits))) }
        }
        if recipe.symbols {
            for _ in 0..<recipe.minimumSymbols { characters.append(try pick(recipe.characters(.symbols))) }
        }
        if characters.count > recipe.length { characters.removeAll() }
        while characters.count < recipe.length { characters.append(try pick(alphabet)) }
        for index in stride(from: characters.count - 1, to: 0, by: -1) {
            characters.swapAt(index, try uniformIndex(index + 1))
        }
        return String(characters)
    }

    public func passphrase(_ recipe: PassphraseRecipe) throws -> String? {
        guard recipe.words > 0 else { return nil }
        var words = try (0..<recipe.words).map { _ in
            let word = try pick(Wordlist.standard)
            return recipe.capitalize ? word.prefix(1).uppercased() + word.dropFirst() : word
        }
        if recipe.includeNumber {
            let slot = try uniformIndex(words.count)
            words[slot] += String(try uniformIndex(10))
        }
        return words.joined(separator: recipe.separator)
    }

    private func pick<Element>(_ source: [Element]) throws -> Element {
        source[try uniformIndex(source.count)]
    }

    private func uniformIndex(_ bound: Int) throws -> Int {
        guard bound > 1 else { return 0 }
        let limit = Int32.max - Int32.max % Int32(bound)
        while true {
            let value = try crypto.randomBytes(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
            if value < UInt32(limit) { return Int(value) % bound }
        }
    }
}
