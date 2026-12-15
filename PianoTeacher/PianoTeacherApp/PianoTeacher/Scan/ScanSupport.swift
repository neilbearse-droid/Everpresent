import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import PianoLessons
import Security
import UIKit
import Vision

/// Getting a photo of sheet music ready to read: flattened, upright and
/// grey, at a size the reader works well with.
enum SheetImage {
    /// Finds the page in a photo and flattens it (undoes the angle the
    /// photo was taken at). Returns the photo unchanged when no page is found.
    static func flatten(_ image: UIImage) async -> UIImage {
        let up = upright(image)
        return await Task.detached(priority: .userInitiated) {
            guard let cg = up.cgImage else { return image }
            let request = VNDetectDocumentSegmentationRequest()
            let handler = VNImageRequestHandler(cgImage: cg)
            guard (try? handler.perform([request])) != nil,
                  let page = request.results?.first, page.confidence > 0.6 else { return image }
            let ci = CIImage(cgImage: cg)
            let w = ci.extent.width, h = ci.extent.height
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * w, y: p.y * h) }
            let filter = CIFilter.perspectiveCorrection()
            filter.inputImage = ci
            filter.topLeft = point(page.topLeft)
            filter.topRight = point(page.topRight)
            filter.bottomLeft = point(page.bottomLeft)
            filter.bottomRight = point(page.bottomRight)
            // A "page" much smaller than the photo is probably a mistake.
            guard let out = filter.outputImage, out.extent.width > w * 0.4, out.extent.height > h * 0.3,
                  let flat = CIContext().createCGImage(out, from: out.extent) else { return image }
            return UIImage(cgImage: flat)
        }.value
    }

    /// Redraws the photo so its pixels are the right way up.
    static func upright(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// A grey copy about `width` pixels wide, for the on-iPad reader.
    static func gray(_ image: UIImage, width: Int = 2000) -> GrayImage? {
        guard let cg = upright(image).cgImage else { return nil }
        let scale = min(1, Double(width) / Double(cg.width))
        let w = max(1, Int(Double(cg.width) * scale)), h = max(1, Int(Double(cg.height) * scale))
        var pixels = [UInt8](repeating: 255, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? GrayImage(width: w, height: h, pixels: pixels) : nil
    }

    /// A JPEG at most `longSide` pixels on its long side, for Claude.
    static func jpeg(_ image: UIImage, longSide: CGFloat = 2000) -> Data? {
        let up = upright(image)
        let scale = min(1, longSide / max(up.size.width, up.size.height))
        let size = CGSize(width: (up.size.width * scale).rounded(), height: (up.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            up.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.82)
    }

    /// The piece's title: the biggest words near the top of the page.
    static func title(_ image: UIImage) async -> String? {
        let up = upright(image)
        return await Task.detached(priority: .utility) {
            guard let cg = up.cgImage else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            guard (try? VNImageRequestHandler(cgImage: cg).perform([request])) != nil else { return nil }
            // Vision's y runs upward: the top quarter of the page is y > 0.75.
            let top = (request.results ?? []).filter { $0.boundingBox.minY > 0.75 }
            let best = top.max { $0.boundingBox.height < $1.boundingBox.height }
            guard let text = best?.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces),
                  text.count >= 2, text.rangeOfCharacter(from: .letters) != nil else { return nil }
            return text
        }.value
    }
}

/// Reads one or more pages on the iPad and joins them into one piece.
enum SheetReading {
    struct Outcome {
        var score: SheetScore
        /// 0…1: the share of bars whose beats added up.
        var confidence: Double
    }

    static func onDevice(_ pages: [UIImage]) async throws -> Outcome {
        var title = ""
        if let first = pages.first { title = await SheetImage.title(first) ?? "" }
        let grays = pages.compactMap { SheetImage.gray($0) }
        let pageTitle = title
        return try await Task.detached(priority: .userInitiated) {
            var joined: SheetScore?
            var confidences: [Double] = []
            var lastError: Error?
            for image in grays {
                do {
                    let r = try PhotoReader.read(image, title: pageTitle)
                    confidences.append(r.confidence)
                    if joined == nil { joined = r.score } else { joined!.measures += r.score.measures }
                } catch { lastError = error }
            }
            guard let joined else { throw lastError ?? PhotoReader.Failure.noStaves }
            return Outcome(score: joined, confidence: confidences.reduce(0, +) / Double(max(1, confidences.count)))
        }.value
    }

    /// Sends the pages to Claude and returns what it read.
    static func withClaude(_ pages: [UIImage], key: String) async throws -> SheetScore {
        let jpegs = pages.compactMap { SheetImage.jpeg($0) }.map { ClaudeSheetReader.Page(data: $0, mediaType: "image/jpeg") }
        let request = try ClaudeSheetReader.request(pages: jpegs, apiKey: key)
        let (data, response) = try await URLSession.shared.data(for: request)
        return try ClaudeSheetReader.score(from: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// The grown-up's Anthropic API key, kept in the iPad's Keychain.
enum APIKeyStore {
    private static let service = "PianoTeacher.anthropic"

    static var key: String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    static var hasKey: Bool { key != nil }

    /// Saves (or, with an empty string, removes) the key. Returns false if the
    /// Keychain refused; an existing key is only replaced once the new one is
    /// stored, so a failed save never loses the old key.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(trimmed.utf8)
        let update = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
