//
//  FilePresenter.swift
//  Relay
//
//  Opens local files in Quick Look (which brings its own Done, Share and Markup
//  controls) or the share sheet, presented from the top-most view controller.
//

import QuickLook
import UIKit

@MainActor
enum FilePresenter {
    /// Quick Look holds its data source weakly.
    private static var source: PreviewSource?

    static func preview(_ urls: [URL], selecting index: Int = 0) {
        guard !urls.isEmpty, let host = topViewController() else { return }
        let source = PreviewSource(urls: urls)
        self.source = source
        let controller = QLPreviewController()
        controller.dataSource = source
        controller.currentPreviewItemIndex = min(max(index, 0), urls.count - 1)
        host.present(controller, animated: true)
    }

    static func share(_ urls: [URL]) {
        guard !urls.isEmpty, let host = topViewController() else { return }
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        host.present(controller, animated: true)
    }

    /// Writes `text` to a temporary file named `name` and shares it.
    static func share(text: String, named name: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share/\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent(AssistantFileStore.sanitizedName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            share([url])
        } catch {
            appLog(.error, category: .ui, "[share] \(error.localizedDescription)")
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private final class PreviewSource: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]

        init(urls: [URL]) { self.urls = urls }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }
}
