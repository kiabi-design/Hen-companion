import UIKit
import UniformTypeIdentifiers

/// Системный выбор файлов в режиме копирования. Открытие «на месте» (как в fileImporter)
/// в LiveContainer не работает.
@MainActor
final class FilePicker: NSObject, UIDocumentPickerDelegate {
    private static var active: FilePicker?
    private let onPick: @MainActor ([URL]) -> Void

    private init(onPick: @escaping @MainActor ([URL]) -> Void) { self.onPick = onPick }

    static func present(multiple: Bool = false, onPick: @escaping @MainActor ([URL]) -> Void) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let delegate = FilePicker(onPick: onPick)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.delegate = delegate
        active = delegate
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        onPick(urls)
        Self.active = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { Self.active = nil }
}

/// Удаляет временную копию файла; чужие и постоянные файлы не трогает.
func removeTemporaryCopy(_ url: URL) {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
    if url.resolvingSymlinksInPath().path.hasPrefix(tmp) { try? FileManager.default.removeItem(at: url) }
}
