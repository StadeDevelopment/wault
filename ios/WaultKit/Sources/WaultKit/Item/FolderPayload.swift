import Foundation

enum FolderPayload {
    private static let marker: UInt16 = 0

    static func encode(name: String, icon: String) -> String {
        let name = KotlinText.trimmed(name)
        let icon = KotlinText.trimmed(icon)
        return icon.isEmpty ? name : "\u{0}\(icon)\u{0}\(name)"
    }

    static func decode(_ raw: String) -> (name: String, icon: String) {
        let units = Array(raw.utf16)
        guard units.first == marker, let end = units.dropFirst().firstIndex(of: marker) else { return (raw, "") }
        return (
            String(decoding: units[(end + 1)...], as: UTF16.self),
            String(decoding: units[1..<end], as: UTF16.self)
        )
    }
}
