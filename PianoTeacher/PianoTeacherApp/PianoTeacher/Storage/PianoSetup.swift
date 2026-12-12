import Foundation
import PianoEar
import SwiftData

/// One calibration of one piano (noise floor and tuning). The newest one is
/// used. Stored with SwiftData; the calibration itself is kept as JSON so the
/// engine's types stay free of persistence concerns.
@Model
final class PianoSetup {
    var name: String
    var measuredAt: Date
    var calibrationJSON: Data

    init(name: String = "Our piano", calibration: Calibration) {
        self.name = name
        self.measuredAt = calibration.measuredAt
        self.calibrationJSON = (try? JSONEncoder().encode(calibration)) ?? Data()
    }

    var calibration: Calibration? {
        try? JSONDecoder().decode(Calibration.self, from: calibrationJSON)
    }

    /// The most recent calibration, if any.
    @MainActor
    static func latest(in context: ModelContext) -> Calibration? {
        var descriptor = FetchDescriptor<PianoSetup>(sortBy: [SortDescriptor(\.measuredAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.calibration
    }
}
