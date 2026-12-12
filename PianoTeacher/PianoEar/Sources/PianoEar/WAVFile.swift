import Foundation

/// Minimal WAV reading and writing for fixtures. Reads 16-bit, 24-bit,
/// 32-bit integer and 32-bit float PCM, any channel count (mixed to mono).
/// Writes mono 32-bit float (lossless for fixture clips).
public enum WAVFile {
    public enum WAVError: Error, CustomStringConvertible {
        case notWAV, unsupportedFormat(Int, Int), missingData
        public var description: String {
            switch self {
            case .notWAV: return "Not a RIFF/WAVE file"
            case .unsupportedFormat(let fmt, let bits): return "Unsupported WAV format \(fmt) with \(bits) bits"
            case .missingData: return "WAV has no data chunk"
            }
        }
    }

    public static func read(_ url: URL) throws -> (samples: [Float], sampleRate: Double) {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> (samples: [Float], sampleRate: Double) {
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> UInt32 { UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24 }
        func u16(_ o: Int) -> UInt16 { UInt16(bytes[o]) | UInt16(bytes[o + 1]) << 8 }
        guard bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { throw WAVError.notWAV }

        var format = 0, channels = 1, rate = 44100.0, bits = 16
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let size = Int(u32(offset + 4))
            let body = offset + 8
            if id == "fmt " {
                format = Int(u16(body))
                channels = Int(u16(body + 2))
                rate = Double(u32(body + 4))
                bits = Int(u16(body + 14))
                if format == 0xFFFE, size >= 26 { format = Int(u16(body + 24)) } // WAVE_FORMAT_EXTENSIBLE
            } else if id == "data" {
                let end = min(bytes.count, body + size)
                let bytesPerSample = bits / 8
                let frameBytes = bytesPerSample * channels
                guard frameBytes > 0 else { throw WAVError.unsupportedFormat(format, bits) }
                let frames = (end - body) / frameBytes
                var out = [Float](repeating: 0, count: frames)
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels {
                        let o = body + f * frameBytes + c * bytesPerSample
                        switch (format, bits) {
                        case (1, 16): sum += Float(Int16(bitPattern: u16(o))) / 32768
                        case (1, 24):
                            let v = Int32(bitPattern: UInt32(bytes[o]) << 8 | UInt32(bytes[o + 1]) << 16 | UInt32(bytes[o + 2]) << 24) >> 8
                            sum += Float(v) / 8_388_608
                        case (1, 32): sum += Float(Int32(bitPattern: u32(o))) / 2_147_483_648
                        case (3, 32): sum += Float(bitPattern: u32(o))
                        default: throw WAVError.unsupportedFormat(format, bits)
                        }
                    }
                    out[f] = sum / Float(channels)
                }
                return (out, rate)
            }
            offset = body + size + (size & 1)
        }
        throw WAVError.missingData
    }

    public static func encode(samples: [Float], sampleRate: Double) -> Data {
        var d = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let dataBytes = UInt32(samples.count * 4)
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16)
        put16(3); put16(1)                                   // IEEE float, mono
        put32(UInt32(sampleRate)); put32(UInt32(sampleRate) * 4)
        put16(4); put16(32)
        d.append(contentsOf: Array("data".utf8)); put32(dataBytes)
        for s in samples { put32(s.bitPattern) }
        return d
    }

    public static func write(samples: [Float], sampleRate: Double, to url: URL) throws {
        try encode(samples: samples, sampleRate: sampleRate).write(to: url)
    }
}

/// The sidecar label EarLab writes next to each recorded clip
/// (`c4_medium_1.wav` + `c4_medium_1.json`).
public struct FixtureLabel: Codable, Sendable, Equatable {
    /// single, interval, triad, repeated, soft, pedal, silence
    public var category: String
    /// Notes that were played together (MIDI numbers).
    public var notes: [Int]
    /// How many times they were struck in the clip.
    public var strikes: Int
    /// soft, medium or loud.
    public var dynamic: String
    public var pedal: Bool
    /// Piano tuning measured at recording time, if calibrated.
    public var a4Hz: Double?
    public var note: String?

    public init(category: String, notes: [Int], strikes: Int = 1, dynamic: String = "medium",
                pedal: Bool = false, a4Hz: Double? = nil, note: String? = nil) {
        self.category = category; self.notes = notes; self.strikes = strikes
        self.dynamic = dynamic; self.pedal = pedal; self.a4Hz = a4Hz; self.note = note
    }
}
