import AVFoundation
import Foundation
import SwiftData

/// A Then & Now recording of a kid playing a piece. The audio lives in
/// Documents/Takes/<id>.m4a and never leaves the iPad.
@Model
final class Take {
    var id: UUID = UUID()
    var profileID: UUID?
    var pieceID: String = ""
    var title: String = ""
    var recordedAt: Date = Date()
    var seconds: Double = 0

    init(profileID: UUID?, pieceID: String, title: String, seconds: Double) {
        self.profileID = profileID
        self.pieceID = pieceID
        self.title = title
        self.seconds = seconds
    }

    var url: URL { TakeStore.folder.appendingPathComponent("\(id.uuidString).m4a") }
}

enum TakeStore {
    static var folder: URL {
        let url = URL.documentsDirectory.appendingPathComponent("Takes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes mono samples as AAC, after trimming silence at both ends.
    static func save(_ samples: [Float], sampleRate: Double, to url: URL) throws -> Double {
        let trimmed = trim(samples, sampleRate: sampleRate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, trimmed.count)))
        else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = AVAudioFrameCount(trimmed.count)
        trimmed.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: trimmed.count)
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        return Double(trimmed.count) / sampleRate
    }

    /// Drops quiet lead-in and tail, keeping a little air around the playing.
    private static func trim(_ s: [Float], sampleRate: Double) -> [Float] {
        let hop = max(1, Int(sampleRate / 50))
        var peak: Float = 0
        for x in s { peak = max(peak, abs(x)) }
        let threshold = peak * 0.08
        var first = 0, last = s.count
        if let i = stride(from: 0, to: s.count, by: hop).first(where: { maxAbs(s, $0, hop) > threshold }) { first = i }
        if let i = stride(from: 0, to: s.count, by: hop).reversed().first(where: { maxAbs(s, $0, hop) > threshold }) { last = min(s.count, i + hop) }
        let pad = Int(sampleRate * 0.4)
        let lo = max(0, first - pad), hi = min(s.count, last + pad * 2)
        return lo < hi ? Array(s[lo..<hi]) : s
    }

    private static func maxAbs(_ s: [Float], _ start: Int, _ hop: Int) -> Float {
        var m: Float = 0
        for i in start..<min(s.count, start + hop) { m = max(m, abs(s[i])) }
        return m
    }

    static func delete(_ take: Take) {
        try? FileManager.default.removeItem(at: take.url)
    }
}
