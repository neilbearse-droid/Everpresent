import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Reading a photo of sheet music with Claude (Anthropic's API).
//
// This is the one feature that uses the internet, and only when a grown-up
// has added an API key and someone taps "Ask Claude to read it". The photo
// goes to Anthropic; nothing else about the family does.
//
// This file builds the request and reads the answer. The app sends it
// (URLSession) and keeps the key in the Keychain. Swift has no official
// Anthropic SDK, so this is plain HTTP.

public enum ClaudeSheetReader {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let model = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"
    /// If Claude declines a request, the API retries it on a suitable model.
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public struct Page: Sendable {
        public var data: Data
        /// "image/jpeg" or "image/png".
        public var mediaType: String
        public init(data: Data, mediaType: String) {
            self.data = data
            self.mediaType = mediaType
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noKey
        case http(Int, String)
        case declined
        case cutOff
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .noKey: "Add an Anthropic API key in Grown-ups first."
            case .http(401, _): "The API key didn't work. Check it in Grown-ups."
            case .http(429, _): "Claude is busy right now. Try again in a minute."
            case .http(let code, let message): "Claude couldn't read it (error \(code)). \(message)"
            case .declined: "Claude wouldn't read this one."
            case .cutOff: "That piece was too long to read in one go. Try one page at a time."
            case .unreadable(let why): "Claude's answer didn't make sense: \(why)"
            }
        }
    }

    static let instructions = """
    You are reading a photo of piano sheet music for a children's piano-teaching app. \
    Transcribe exactly what is printed, bar by bar, into the JSON format requested.

    Rules:
    - The pages are in order. Read every system left to right, top to bottom.
    - Treble staff = "right" hand, bass staff = "left" hand. If there is only one staff, use the hand its clef suggests (treble = right, bass = left).
    - Every bar (measure) becomes one entry in "measures", in order, with the right-hand and left-hand items in time order.
    - An item is a note, a chord (several notes struck together), or a rest (empty "notes").
    - Write SOUNDING pitches with octave numbers, where middle C is C4: apply the key signature and any accidentals, which last until the end of the bar. Use # and b, e.g. "F#4", "Bb3".
    - If a staff has two voices, merge them: notes that start together form one chord. Keep the items in time order and make each item last until the next one starts.
    - Tied notes: write the note once, with the length of its first part; write the tied-over part as a rest.
    - Triplets: use the nearest plain length (eighth or sixteenth). Grace notes: leave out. Repeats: write the music once.
    - "fingers": the printed finger numbers (1-5) for each note in the item, or [] if none are printed.
    - "tempo": the metronome mark if printed, otherwise a guess from the tempo word (Adagio 66, Andante 80, Moderato 100, Allegretto 112, Allegro 132), otherwise 90.
    - "title": the title printed on the page, or "" if there is none.
    - If the photo is not sheet music, return an empty "measures" list.
    Be careful with ledger lines and with the bass clef (its lines are G2 B2 D3 F3 A3, bottom to top). Treble clef lines are E4 G4 B4 D5 F5.
    """

    /// The JSON shape Claude must answer in (structured outputs).
    static var schema: [String: Any] {
        let item: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["notes", "duration", "dotted", "fingers"],
            "properties": [
                "notes": ["type": "array", "items": ["type": "string"]],
                "duration": ["type": "string", "enum": SheetScore.Length.allCases.map(\.rawValue)],
                "dotted": ["type": "boolean"],
                "fingers": ["type": "array", "items": ["type": "integer"]],
            ],
        ]
        let measure: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["right", "left"],
            "properties": ["right": ["type": "array", "items": item], "left": ["type": "array", "items": item]],
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["title", "tempo", "timeSignature", "keySignature", "measures"],
            "properties": [
                "title": ["type": "string"],
                "tempo": ["type": "number"],
                "timeSignature": ["type": "array", "items": ["type": "integer"]],
                "keySignature": ["type": "integer", "description": "Number of sharps (positive) or flats (negative)."],
                "measures": ["type": "array", "items": measure],
            ],
        ]
    }

    /// The HTTP request (without the key header, which the app adds).
    public static func request(pages: [Page], apiKey: String) throws -> URLRequest {
        var content: [[String: Any]] = pages.map { page in
            ["type": "image", "source": ["type": "base64", "media_type": page.mediaType,
                                         "data": page.data.base64EncodedString()]]
        }
        content.append(["type": "text", "text": pages.count == 1
            ? "Here is the page. Transcribe it."
            : "Here are \(pages.count) pages of one piece, in order. Transcribe it."])
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": instructions,
            "messages": [["role": "user", "content": content]],
            "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": schema]],
            "fallbacks": "default",
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Reads the API's answer into a score.
    public static func score(from data: Data, status: Int) throws -> SheetScore {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            let message = ((json?["error"] as? [String: Any])?["message"] as? String) ?? ""
            throw Failure.http(status, message)
        }
        guard let json else { throw Failure.unreadable("not JSON") }
        switch json["stop_reason"] as? String {
        case "refusal": throw Failure.declined
        case "max_tokens": throw Failure.cutOff
        default: break
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.last(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let textData = text.data(using: .utf8) else { throw Failure.unreadable("no answer") }
        var score: SheetScore
        do {
            score = try JSONDecoder().decode(SheetScore.self, from: textData)
            score.title = score.title.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        // "Not sheet music" comes back as an empty score: don't replace the
        // on-device reading with nothing.
        guard score.hasNotes else { throw Failure.unreadable("no notes found on the page") }
        return score
    }
}
