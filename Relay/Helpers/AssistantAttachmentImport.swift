//
//  AssistantAttachmentImport.swift
//  Relay
//
//  Turns what the user picks — library photos, files — into assistant attachments:
//  images as JPEG sized for vision models, PDFs with their text extracted, and text
//  files as they are. Other kinds are refused, with a message saying why.
//  Shared with Relay for Mac, where images go through ImageIO instead of UIKit.
//

import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

enum AssistantAttachmentImport {
    struct Prepared: Sendable {
        let data: Data
        let name: String
        let kind: AssistantFile.Kind
        let mimeType: String
        let extractedText: String?
    }

    enum ImportError: LocalizedError {
        case unsupported(String)
        case tooLarge(String)
        case unreadable(String)
        case noText(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let name): return "「\(name)」不是图片、PDF 或文本文件，暂不支持"
            case .tooLarge(let name): return "「\(name)」太大了"
            case .unreadable(let name): return "无法读取「\(name)」"
            case .noText(let name): return "「\(name)」里没有可读取的文字（可能是扫描件）"
            }
        }
    }

    /// Long edge of images sent to the model. Larger images are scaled down by the
    /// providers anyway, after being uploaded in full.
    static let maxImageDimension: CGFloat = 1568
    /// Largest source image read (it is re-encoded much smaller).
    private static let maxSourceImageBytes = 50 * 1024 * 1024

    // MARK: - Files

    static func prepareFile(at url: URL) throws -> Prepared {
        let name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let isImage = type?.conforms(to: .image) == true
        guard size <= (isImage ? maxSourceImageBytes : AssistantFileStore.maxBytes) else {
            throw ImportError.tooLarge(name)
        }
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable(name) }

        if isImage {
            return try prepareImage(data: data, name: name)
        }
        if type?.conforms(to: .pdf) == true {
            let text = PDFDocument(data: data)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw ImportError.noText(name) }
            return Prepared(data: data, name: name, kind: .pdf, mimeType: "application/pdf", extractedText: text)
        }
        // Scripts, JSON, configuration and logs often carry no text type (or an
        // unknown extension), so anything that decodes as text is accepted.
        guard AssistantFileStore.decodeText(data) != nil else { throw ImportError.unsupported(name) }
        let mimeType = type?.preferredMIMEType ?? AssistantFileStore.mimeType(forTextFile: name)
        return Prepared(data: data, name: name, kind: .text, mimeType: mimeType, extractedText: nil)
    }

    // MARK: - Images

    static func prepareImage(from provider: NSItemProvider) async throws -> Prepared {
        let name = provider.suggestedName ?? "图片"
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: ImportError.unreadable(name))
                }
            }
        }
        return try await Task.detached(priority: .userInitiated) {
            guard data.count <= maxSourceImageBytes else { throw ImportError.tooLarge(name) }
            return try prepareImage(data: data, name: name)
        }.value
    }

    /// Re-encodes image `data` as a JPEG no larger than `maxImageDimension`, upright.
    static func prepareImage(data: Data, name: String) throws -> Prepared {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { throw ImportError.unreadable(name) }
        return try prepareImage(image, name: name)
        #else
        guard let jpeg = downscaledJPEG(data) else { throw ImportError.unreadable(name) }
        return prepared(jpeg: jpeg, name: name)
        #endif
    }

    private static func prepared(jpeg: Data, name: String) -> Prepared {
        let stem = (name as NSString).deletingPathExtension
        return Prepared(data: jpeg, name: (stem.isEmpty ? "图片" : stem) + ".jpg", kind: .image,
                        mimeType: "image/jpeg", extractedText: nil)
    }

    #if canImport(UIKit)
    /// Re-encodes `image` as a JPEG no larger than `maxImageDimension`, upright.
    static func prepareImage(_ image: UIImage, name: String) throws -> Prepared {
        let size = image.size
        guard size.width > 0, size.height > 0 else { throw ImportError.unreadable(name) }
        let scale = min(1, maxImageDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpeg = rendered.jpegData(compressionQuality: 0.85) else { throw ImportError.unreadable(name) }
        return prepared(jpeg: jpeg, name: name)
    }
    #else
    /// ImageIO's thumbnail of the first frame: scaled down (never up) to
    /// `maxImageDimension`, EXIF orientation applied, flattened onto white since
    /// JPEG has no alpha, in sRGB.
    private static func downscaledJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxImageDimension),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let flattened = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
    #endif
}
