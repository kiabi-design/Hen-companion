import Foundation

/// Минимальный разбор param.sfo (PSF) PS4. Little-endian.
enum SfoParser {
    static func parse(_ data: Data) -> [String: String] {
        var out: [String: String] = [:]
        let b = [UInt8](data)
        if b.count < 20 { return out }
        if !(b[0] == 0 && b[1] == 0x50 && b[2] == 0x53 && b[3] == 0x46) { return out }
        func u16(_ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) }
        func u32(_ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24) }
        let keyTable = u32(8)
        let dataTable = u32(12)
        let count = u32(16)
        if count < 0 || count > 512 { return out }
        for i in 0..<count {
            let e = 20 + i * 16
            if e + 16 > b.count { break }
            let keyOff = u16(e)
            let type = u16(e + 2)
            let dataLen = u32(e + 4)
            let dataOff = u32(e + 12)
            guard let key = cString(b, keyTable + keyOff), !key.isEmpty else { continue }
            let pos = dataTable + dataOff
            if pos < 0 || pos >= b.count { continue }
            let len = min(dataLen, b.count - pos)
            if len < 0 { continue }
            if type == 0x0204 {
                var bytes = Array(b[pos..<(pos + len)])
                if let nul = bytes.firstIndex(of: 0) { bytes = Array(bytes[0..<nul]) }
                out[key] = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if type == 0x0404 && len >= 4 && pos + 4 <= b.count {
                out[key] = String(Int32(truncatingIfNeeded: u32(pos)))
            }
        }
        return out
    }

    private static func cString(_ b: [UInt8], _ pos: Int) -> String? {
        if pos < 0 || pos >= b.count { return nil }
        var end = pos
        while end < b.count && b[end] != 0 { end += 1 }
        return String(decoding: b[pos..<end], as: UTF8.self)
    }
}
