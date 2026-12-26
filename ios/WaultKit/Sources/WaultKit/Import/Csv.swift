import Foundation

enum Csv {
    static func parse(_ text: String) -> [[String]] {
        let quote = UInt16(ascii: "\""), comma = UInt16(ascii: ",")
        let lineFeed = UInt16(ascii: "\n"), carriageReturn = UInt16(ascii: "\r")
        var source = Array(text.utf16)
        if source.first == 0xfeff { source.removeFirst() }
        var rows = [[String]](), row = [String](), field = [UInt16]()
        var quoted = false, fieldStarted = false, index = 0

        func endField() {
            row.append(String(decoding: field, as: UTF16.self))
            field.removeAll()
            fieldStarted = false
        }

        func endRow() {
            endField()
            if row.count > 1 || !row[0].isEmpty { rows.append(row) }
            row.removeAll()
        }

        while index < source.count {
            let unit = source[index]
            let next = index + 1 < source.count ? source[index + 1] : nil
            if quoted, unit == quote, next == quote {
                field.append(quote)
                index += 2
                continue
            }
            if unit == quote, quoted || !fieldStarted {
                quoted.toggle()
                fieldStarted = true
            } else if !quoted, unit == comma {
                endField()
            } else if !quoted, unit == lineFeed || unit == carriageReturn {
                if unit == carriageReturn, next == lineFeed { index += 1 }
                endRow()
            } else {
                field.append(unit)
                fieldStarted = true
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

private extension UInt16 {
    init(ascii: Unicode.Scalar) { self = UInt16(ascii.value) }
}
