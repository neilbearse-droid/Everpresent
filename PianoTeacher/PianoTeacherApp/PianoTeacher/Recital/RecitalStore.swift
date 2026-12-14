import Compression
import Foundation
import PianoLessons

/// Each player's recital plan (one at a time), kept on this iPad.
enum RecitalStore {
    private static func key(_ id: UUID?) -> String { "recital-\(id?.uuidString ?? "none")" }

    static func load(_ profileID: UUID?) -> RecitalPlan? {
        guard let data = UserDefaults.standard.data(forKey: key(profileID)) else { return nil }
        return try? JSONDecoder().decode(RecitalPlan.self, from: data)
    }

    static func save(_ plan: RecitalPlan?, for profileID: UUID?) {
        if let plan, let data = try? JSONEncoder().encode(plan) {
            UserDefaults.standard.set(data, forKey: key(profileID))
        } else {
            UserDefaults.standard.removeObject(forKey: key(profileID))
        }
    }
}

/// Pieces the family imported (a teacher's sheet music, as MusicXML). Kept
/// as JSON lessons in the app's own folder on this iPad, never uploaded.
enum PieceStore {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "MyPieces", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Loads every saved piece so `LessonLibrary.lesson(id)` can find it.
    static func loadAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        let lessons = files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Lesson.self, from: Data(contentsOf: $0)) }
        MyPieces.shared.set(lessons)
    }

    static func save(_ lesson: Lesson) throws {
        let data = try JSONEncoder().encode(lesson)
        try data.write(to: folder.appending(path: "\(lesson.id).json"), options: .atomic)
        MyPieces.shared.add(lesson)
    }

    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: "\(id).json"))
        MyPieces.shared.remove(id)
    }

    /// Reads a MusicXML file (`.musicxml`, `.xml`, or compressed `.mxl`).
    static func read(_ url: URL) throws -> MusicXMLImport.Result {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var data = try Data(contentsOf: url)
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {     // "PK": a zip, so .mxl
            guard let score = Zip.musicXMLScore(in: data) else { throw MusicXMLImport.Failure.notMusicXML }
            data = score
        }
        let name = url.deletingPathExtension().lastPathComponent
        return try MusicXMLImport.lesson(from: data, id: MyPieces.idPrefix + UUID().uuidString.prefix(8).lowercased(),
                                         fallbackTitle: name.isEmpty ? "My piece" : name)
    }
}

/// Just enough zip reading for `.mxl` files (compressed MusicXML).
enum Zip {
    /// The score inside an `.mxl`: the file `META-INF/container.xml` points
    /// to, else the first XML file outside META-INF.
    static func musicXMLScore(in data: Data) -> Data? {
        let files = entries(data)
        if let container = files["META-INF/container.xml"].flatMap({ String(data: $0, encoding: .utf8) }),
           let range = container.range(of: #"full-path="([^"]+)""#, options: .regularExpression) {
            let path = container[range].dropFirst("full-path=\"".count).dropLast()
            if let score = files[String(path)] { return score }
        }
        return files.first { !$0.key.hasPrefix("META-INF") && ($0.key.hasSuffix(".xml") || $0.key.hasSuffix(".musicxml")) }?.value
    }

    /// Every file in a zip, by name. Unreadable entries are skipped.
    static func entries(_ data: Data) -> [String: Data] {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { i + 1 < bytes.count ? Int(bytes[i]) | Int(bytes[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { i + 3 < bytes.count ? u16(i) | u16(i + 2) << 16 : 0 }

        // End of central directory: the last "PK\5\6".
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 65_557) {
            if u32(i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return [:] }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var out: [String: Data] = [:]
        for _ in 0..<count {
            guard u32(p) == 0x0201_4B50 else { break }
            let method = u16(p + 10)
            let compressed = u32(p + 20), size = u32(p + 24)
            let nameLength = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32)
            let local = u32(p + 42)
            guard p + 46 + nameLength <= bytes.count else { break }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extra + comment

            guard u32(local) == 0x0403_4B50 else { continue }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + compressed <= bytes.count, size < 50_000_000 else { continue }
            let chunk = Array(bytes[start..<(start + compressed)])
            switch method {
            case 0: out[name] = Data(chunk)
            case 8: if let d = inflate(chunk, size: size) { out[name] = d }
            default: continue
            }
        }
        return out
    }

    /// Raw DEFLATE (what zip uses) via Apple's Compression framework.
    private static func inflate(_ input: [UInt8], size: Int) -> Data? {
        guard size > 0, !input.isEmpty else { return size == 0 ? Data() : nil }
        var output = [UInt8](repeating: 0, count: size)
        let written = input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, size, src.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? Data(output) : nil
    }
}
