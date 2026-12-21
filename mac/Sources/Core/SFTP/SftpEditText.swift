import Foundation

// Exact 1:1 port of Windows `SftpEditText.cs`.
// Decodes up to 4 MB of text, preserving UTF-8 / UTF-8 BOM / UTF-16 LE / UTF-16 BE and
// LF / CRLF / CR / Mixed line endings verbatim across edits, while rejecting NUL, binary,
// control characters, UTF-32, and invalid UTF sequences.

final class SftpEditText: Sendable {
    static let maxBytes = 4 * 1024 * 1024

    private enum EolKind: UInt8, Sendable {
        case lf = 0
        case crlf = 1
        case cr = 2
    }

    let encoding: SftpTextEncoding
    let lineEnding: SftpLineEnding
    /// Editor-normalized text (LF line endings for macOS text views; `encode(_:)` accepts LF/CRLF/CR).
    let text: String
    /// Display string matching Windows `"UTF-8 · LF"`, `"UTF-16 LE · Mixed"`, etc.
    let format: String

    private let defaultEol: EolKind
    private let mixedEols: [EolKind]?

    private init(
        encoding: SftpTextEncoding,
        lineEnding: SftpLineEnding,
        defaultEol: EolKind,
        mixedEols: [EolKind]?,
        text: String
    ) {
        self.encoding = encoding
        self.lineEnding = lineEnding
        self.defaultEol = defaultEol
        self.mixedEols = mixedEols
        self.text = text
        self.format = "\(encoding.rawValue) · \(lineEnding.rawValue)"
    }

    static func decode(_ data: Data) -> SftpEditText? {
        guard data.count <= maxBytes else { return nil }

        let bytes = [UInt8](data)
        let encoding: SftpTextEncoding
        let bomLen: Int

        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            encoding = .utf8BOM
            bomLen = 3
        } else if bytes.count >= 4 && bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == 0x00 && bytes[3] == 0x00 {
            return nil // Reject UTF-32 LE
        } else if bytes.count >= 4 && bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF {
            return nil // Reject UTF-32 BE
        } else if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
            encoding = .utf16LE
            bomLen = 2
        } else if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
            encoding = .utf16BE
            bomLen = 2
        } else {
            encoding = .utf8
            bomLen = 0
        }

        let payload = bytes[bomLen...]
        let decoded: String

        switch encoding {
        case .utf8, .utf8BOM:
            if payload.contains(0) { return nil }
            guard let str = decodeStrictUTF8(payload) else { return nil }
            decoded = str
        case .utf16LE:
            guard (payload.count & 1) == 0 else { return nil }
            guard let str = decodeStrictUTF16(payload, littleEndian: true) else { return nil }
            decoded = str
        case .utf16BE:
            guard (payload.count & 1) == 0 else { return nil }
            guard let str = decodeStrictUTF16(payload, littleEndian: false) else { return nil }
            decoded = str
        }

        // Scan Unicode scalars (exact match for char.IsControl, rejecting NUL/control except \t, \r, \n).
        let scalars = Array(decoded.unicodeScalars)
        var lf = 0
        var crlf = 0
        var cr = 0
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 0x0D { // \r
                if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    crlf += 1
                    i += 2
                } else {
                    cr += 1
                    i += 1
                }
            } else if v == 0x0A { // \n
                lf += 1
                i += 1
            } else {
                if v != 0x09 && isControlScalar(v) {
                    return nil
                }
                i += 1
            }
        }

        let kinds = (lf > 0 ? 1 : 0) + (crlf > 0 ? 1 : 0) + (cr > 0 ? 1 : 0)
        let defaultEol: EolKind
        if lf >= crlf && lf >= cr {
            defaultEol = .lf
        } else if crlf >= cr {
            defaultEol = .crlf
        } else {
            defaultEol = .cr
        }

        let lineEnding: SftpLineEnding
        if kinds > 1 {
            lineEnding = .mixed
        } else {
            switch defaultEol {
            case .lf: lineEnding = .lf
            case .crlf: lineEnding = .crlf
            case .cr: lineEnding = .cr
            }
        }

        var mixed: [EolKind]? = kinds > 1 ? [] : nil
        mixed?.reserveCapacity(lf + crlf + cr)

        let normalizedText: String
        if crlf == 0 && cr == 0 {
            normalizedText = decoded
        } else {
            normalizedText = rewriteBreaks(scalars: scalars, targetEol: .lf, recordEols: &mixed)
        }

        return SftpEditText(
            encoding: encoding,
            lineEnding: lineEnding,
            defaultEol: defaultEol,
            mixedEols: mixed,
            text: normalizedText
        )
    }

    func encode(_ editedText: String) -> Data {
        let output: String
        if let origEols = mixedEols {
            output = rewriteMixed(editedText, origEols: origEols)
        } else {
            output = rewriteUniform(editedText)
        }

        switch encoding {
        case .utf8:
            return Data(output.utf8)
        case .utf8BOM:
            var out = Data([0xEF, 0xBB, 0xBF])
            out.append(contentsOf: output.utf8)
            return out
        case .utf16LE:
            var out = Data(capacity: 2 + output.utf16.count * 2)
            out.append(contentsOf: [0xFF, 0xFE])
            for unit in output.utf16 {
                out.append(UInt8(unit & 0xFF))
                out.append(UInt8(unit >> 8))
            }
            return out
        case .utf16BE:
            var out = Data(capacity: 2 + output.utf16.count * 2)
            out.append(contentsOf: [0xFE, 0xFF])
            for unit in output.utf16 {
                out.append(UInt8(unit >> 8))
                out.append(UInt8(unit & 0xFF))
            }
            return out
        }
    }

    private func rewriteUniform(_ input: String) -> String {
        let scalars = Array(input.unicodeScalars)
        var lf = 0, crlf = 0, cr = 0
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 0x0D {
                if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    crlf += 1; i += 2
                } else {
                    cr += 1; i += 1
                }
            } else if v == 0x0A {
                lf += 1; i += 1
            } else {
                i += 1
            }
        }
        let unchanged = (defaultEol == .crlf && lf == 0 && cr == 0)
            || (defaultEol == .lf && crlf == 0 && cr == 0)
            || (defaultEol == .cr && crlf == 0 && lf == 0)
        if unchanged { return input }
        var ignored: [EolKind]? = nil
        return Self.rewriteBreaks(scalars: scalars, targetEol: defaultEol, recordEols: &ignored)
    }

    private func rewriteMixed(_ editedText: String, origEols: [EolKind]) -> String {
        let origLines = Self.splitLines(text)
        let newLines = Self.splitLines(editedText)
        let minLines = min(origLines.count, newLines.count)

        var prefix = 0
        while prefix < minLines && origLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < minLines - prefix
            && origLines[origLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        let origBreaks = origEols.count
        let newBreaks = newLines.count - 1
        var result = String()
        result.reserveCapacity(editedText.count + newBreaks)

        for i in 0..<newLines.count {
            result.append(contentsOf: newLines[i])
            if i == newBreaks { break }
            let eol: EolKind
            if i < prefix && i < origBreaks {
                eol = origEols[i]
            } else if suffix > 0 && i > newBreaks - suffix {
                eol = origEols[origBreaks - (newBreaks - i)]
            } else if suffix > 0 && i == newBreaks - suffix && origBreaks - suffix >= prefix {
                eol = origEols[origBreaks - suffix]
            } else if origBreaks == newBreaks {
                eol = origEols[i]
            } else {
                eol = defaultEol
            }
            switch eol {
            case .crlf: result.append("\r\n")
            case .cr: result.append("\r")
            case .lf: result.append("\n")
            }
        }
        return result
    }

    private static func rewriteBreaks(
        scalars: [UnicodeScalar],
        targetEol: EolKind,
        recordEols: inout [EolKind]?
    ) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + 16)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value != 0x0D && s.value != 0x0A {
                out.append(s)
                i += 1
                continue
            }
            let kind: EolKind
            if s.value == 0x0A {
                kind = .lf
                i += 1
            } else if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                kind = .crlf
                i += 2
            } else {
                kind = .cr
                i += 1
            }
            recordEols?.append(kind)
            switch targetEol {
            case .crlf:
                out.append("\r")
                out.append("\n")
            case .cr:
                out.append("\r")
            case .lf:
                out.append("\n")
            }
        }
        return String(out)
    }

    private static func splitLines(_ input: String) -> [Substring] {
        var lines: [Substring] = []
        let view = input.unicodeScalars
        var start = view.startIndex
        var idx = start
        while idx < view.endIndex {
            let v = view[idx].value
            if v == 0x0A {
                lines.append(input[start..<idx])
                idx = view.index(after: idx)
                start = idx
            } else if v == 0x0D {
                lines.append(input[start..<idx])
                let next = view.index(after: idx)
                if next < view.endIndex && view[next].value == 0x0A {
                    idx = view.index(after: next)
                } else {
                    idx = next
                }
                start = idx
            } else {
                idx = view.index(after: idx)
            }
        }
        lines.append(input[start..<view.endIndex])
        return lines
    }

    private static func isControlScalar(_ v: UInt32) -> Bool {
        v < 0x20 || (v >= 0x7F && v <= 0x9F)
    }

    /// Strict UTF-8 decoding (rejects invalid sequences, overlong encodings, surrogates).
    private static func decodeStrictUTF8(_ bytes: ArraySlice<UInt8>) -> String? {
        var iterator = bytes.makeIterator()
        var codec = UTF8()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar):
                scalars.append(scalar)
            case .emptyInput:
                return String(scalars)
            case .error:
                return nil
            }
        }
    }

    /// Strict UTF-16 decoding (rejects unpaired high/low surrogates).
    private static func decodeStrictUTF16(_ bytes: ArraySlice<UInt8>, littleEndian: Bool) -> String? {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var idx = bytes.startIndex
        while idx < bytes.endIndex {
            let b0 = UInt16(bytes[idx])
            let b1 = UInt16(bytes[bytes.index(after: idx)])
            let unit = littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
            units.append(unit)
            idx = bytes.index(idx, offsetBy: 2)
        }
        var iterator = units.makeIterator()
        var codec = UTF16()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(units.count)
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar):
                scalars.append(scalar)
            case .emptyInput:
                return String(scalars)
            case .error:
                return nil
            }
        }
    }
}
