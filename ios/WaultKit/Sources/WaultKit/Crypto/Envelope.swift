import Foundation

struct Envelope: Equatable {
    static let nonceLength = 12
    private static let version: UInt8 = 2
    private static let headerLength = 1 + 4 + nonceLength

    let generation: Int
    let nonce: Data
    let ciphertext: Data

    var encoded: Data {
        let value = UInt32(bitPattern: Int32(truncatingIfNeeded: generation))
        var output = Data([Self.version, UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
        output.append(nonce)
        output.append(ciphertext)
        return output
    }

    init(generation: Int, nonce: Data, ciphertext: Data) {
        self.generation = generation
        self.nonce = nonce
        self.ciphertext = ciphertext
    }

    init?(_ data: Data) {
        let bytes = Data(data)
        guard bytes.count > Self.headerLength, bytes[0] == Self.version else { return nil }
        let value = UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4])
        generation = Int(Int32(bitPattern: value))
        nonce = Data(bytes[5..<Self.headerLength])
        ciphertext = Data(bytes[Self.headerLength...])
    }
}
