import Foundation

struct IncomingPkg: Identifiable {
    let id = UUID()
    let url: URL
}

/// Распознаёт перетащенный файл и отправляет его на место.
extension AppModel {
    /// Загрузка должна начаться прямо в обработчике drop, иначе доступ к чужому файлу может пропасть.
    func receiveDrop(_ providers: [NSItemProvider]) {
        for provider in providers {
            guard let type = provider.registeredTypeIdentifiers.first else { continue }
            let suggested = provider.suggestedName
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] source, _ in
                // Исходный файл удаляется после выхода из замыкания, поэтому копируем здесь.
                let copy = source.flatMap { Self.copyToTemporary($0, suggested: suggested) }
                Task { @MainActor in
                    guard let url = copy else { self?.showToast(L("Не удалось прочитать файл", "Could not read the file")); return }
                    await self?.receiveFile(url)
                }
            }
        }
    }

    nonisolated private static func copyToTemporary(_ source: URL, suggested: String?) -> URL? {
        var name = source.lastPathComponent
        if let s = suggested, !(s as NSString).pathExtension.isEmpty { name = s }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let dest = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private func receiveFile(_ url: URL) async {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        if ext == "pkg" {
            if incomingPkg == nil {
                incomingPkg = IncomingPkg(url: url)
            } else {
                removeTemporaryCopy(url)
                showToast(L("Устанавливайте по одному .pkg", "Install one .pkg at a time"))
            }
            return
        }
        defer { removeTemporaryCopy(url) }

        let folder: String
        switch ext {
        case "bin", "elf":
            importPayload(url) // в список «Payload'ы», без автозапуска
            return
        case "prx":
            folder = "/data/GoldHEN/plugins"
        case "shn", "mc4":
            guard Self.isCheatName(name) else { return rejectCheat(name) }
            folder = "/data/GoldHEN/cheats/\(ext)"
        case "json":
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) else {
                showToast(L("\(name): повреждённый JSON", "\(name): corrupted JSON"))
                return
            }
            if (json as? [String: Any])?["mods"] != nil {
                guard Self.isCheatName(name) else { return rejectCheat(name) }
                folder = "/data/GoldHEN/cheats/json"
            } else {
                folder = "/data/GoldHEN/patches/json"
            }
        case "xml":
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            guard text.contains("<Patch") else {
                showToast(L("\(name): это не файл патча", "\(name): this is not a patch file"))
                return
            }
            folder = "/data/GoldHEN/patches/xml"
        default:
            showToast(L("\(name): неизвестный тип файла. Архивы сначала распакуйте.", "\(name): unknown file type. Extract archives first."))
            return
        }
        await upload(url, to: folder)
    }

    private static func isCheatName(_ name: String) -> Bool {
        name.uppercased().regexMatch("^[A-Z]{4}[0-9]{5}_") != nil
    }

    private func rejectCheat(_ name: String) {
        showToast(L("\(name): имя чита должно быть вида CUSA00000_01.00", "\(name): a cheat file name must look like CUSA00000_01.00"))
    }

    private func upload(_ url: URL, to folder: String) async {
        let target = ip
        let name = url.lastPathComponent
        guard connected, !target.isEmpty else {
            showToast(L("Подключитесь к PS4 и перетащите \(name) ещё раз", "Connect to your PS4 and drop \(name) again"))
            return
        }
        showToast(L("Отправляю \(name)…", "Sending \(name)…"))
        do {
            try await runBlocking {
                let ftp = FtpClient(host: target)
                try ftp.connect()
                defer { ftp.close() }
                try ftp.mkdirs(folder)
                try ftp.upload(remotePath: folder + "/" + name, from: url)
            }
            addLog("drop", "\(name) → \(folder)")
            showToast(folder.hasSuffix("plugins") ? L("Плагин загружен. Включите его в «Моды и читы».", "Plugin uploaded. Enable it in “Mods & Cheats”.") : L("Загружено в \(folder)", "Uploaded to \(folder)"))
            await loadMods()
        } catch {
            addLog("drop", L("ошибка \(name): \(shortError(error))", "error \(name): \(shortError(error))"))
            showToast(L("Ошибка: \(shortError(error))", "Error: \(shortError(error))"))
        }
    }
}
