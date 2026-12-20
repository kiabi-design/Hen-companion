import Foundation

/// Определение HEN по баннеру FTP-сервера (только чтение).
/// Версия в баннере — это версия FTP-сервера, а не самого HEN.
struct HenInfo {
    var name = ""
    var ftpVersion = ""
    var henVersion = ""
    var banner = ""
    var known: Bool { !name.isEmpty }
    var badge: String {
        if !known { return "" }
        return ftpVersion.isEmpty ? name : "\(name) · FTP v\(ftpVersion)"
    }
}

enum HenDetector {
    static func fromBanner(_ raw: String?) -> HenInfo {
        var info = HenInfo()
        guard let raw = raw else { return info }
        var banner = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let m = banner.regexMatch("^220[- ]"), let r = banner.range(of: m[0]) {
            banner = String(banner[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        info.banner = banner
        let low = banner.lowercased()
        if low.contains("goldhen") { info.name = "GoldHEN" }
        else if low.contains("nexhen") { info.name = "nexHEN" }
        else if low.contains("etahen") { info.name = "etaHEN" }
        else if low.contains("mira") { info.name = "Mira" }
        else if low.contains("orbisftp") { info.name = "OrbisFTP" }
        else if low.contains("ftpsrv") { info.name = "ftpsrv" }
        else if low.contains("ps4-ftp") || low.contains("ps4 ftp") { info.name = "ps4-ftp" }
        if info.known,
           let m = banner.regexMatch("[vV](\\d+(?:\\.\\d+){0,3}(?:b\\d+(?:\\.\\d+)?)?)"), m.count > 1 {
            info.ftpVersion = m[1]
        }
        return info
    }

    /// Версия самого HEN из текста конфига/лога — только по явному шаблону.
    static func henVersion(henName: String, text: String) -> String {
        if text.isEmpty { return "" }
        if !henName.isEmpty {
            let p = NSRegularExpression.escapedPattern(for: henName)
                + "[\\s_\\-\\[\\]:]*(?:version|versao|ver)?[\\s_\\-:=]*v?(\\d+\\.\\d+(?:b\\d+(?:\\.\\d+)?)?(?:\\.\\d+)?)"
            if let m = text.regexMatch(p, options: .caseInsensitive), m.count > 1 { return m[1] }
        }
        let j = "\"(?:hen_?version|goldhen_?version|version)\"\\s*:\\s*\"v?(\\d+\\.\\d+(?:b\\d+(?:\\.\\d+)?)?(?:\\.\\d+)?)\""
        if let m = text.regexMatch(j, options: .caseInsensitive), m.count > 1 { return m[1] }
        let k = "^\\s*\\[?\\s*(?:hen_?version|goldhen_?version|version|versao)\\s*\\]?\\s*[=:]\\s*[\"']?v?(\\d+\\.\\d+(?:b\\d+(?:\\.\\d+)?)?(?:\\.\\d+)?)[\"']?\\s*$"
        if let m = text.regexMatch(k, options: [.caseInsensitive, .anchorsMatchLines]), m.count > 1 { return m[1] }
        return ""
    }
}
