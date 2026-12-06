import Foundation
import ImageIO
import PDFKit
import UIKit
import Vision

/// Reads a short excerpt of a file *on this device*: plain text directly, PDF text through PDFKit,
/// and scanned PDFs / images through Vision OCR (always on-device). The excerpt is untrusted data:
/// it only ever feeds a model that proposes, and `ProposalValidator` disposes.
enum ContentExtractor {
    static let maxCharacters = 2_500
    private static let textExtensions: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "log", "tex"]
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "bmp", "gif", "webp"]

    static func canExtract(fileExtension: String) -> Bool {
        let ext = fileExtension.lowercased()
        return ext == "pdf" || textExtensions.contains(ext) || imageExtensions.contains(ext)
    }

    /// Synchronous and CPU-bound: call from a background task.
    static func sample(at url: URL, fileExtension: String) -> String? {
        let ext = fileExtension.lowercased()
        let raw: String?
        if textExtensions.contains(ext) {
            raw = textSample(url)
        } else if ext == "pdf" {
            raw = pdfSample(url)
        } else if imageExtensions.contains(ext) {
            raw = imageSample(url)
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        let cleaned = clean(raw)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(maxCharacters))
    }

    // MARK: Plain text

    private static func textSample(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16 * 1024), !data.isEmpty, !data.contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: PDF

    private static func pdfSample(_ url: URL) -> String? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        var text = ""
        for index in 0..<min(document.pageCount, 3) {
            if let page = document.page(at: index)?.string { text += page + "\n" }
            if text.count >= maxCharacters { break }
        }
        if clean(text).count >= 40 { return text }

        // Little or no embedded text: probably a scan. OCR the first page, bounded in pixel size.
        guard let page = document.page(at: 0) else { return text }
        let box = page.bounds(for: .mediaBox).size
        guard box.width > 0, box.height > 0 else { return text }
        let scale = min(2.0, 1600 / max(box.width, box.height))
        let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
        guard let cgImage = image.cgImage else { return text }
        return recognizeText(in: cgImage) ?? text
    }

    // MARK: Images

    private static func imageSample(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return recognizeText(in: image)
    }

    /// Vision text recognition runs entirely on-device.
    static func recognizeText(in image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: Cleanup

    static func clean(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" ? " " : Character(scalar)
        }
        // Keep line breaks (headings matter) but collapse runs of blanks and empty lines.
        let lines = String(scalars).split(separator: "\n", omittingEmptySubsequences: true).map { line in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        }.filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}
