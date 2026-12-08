import Foundation

/// Each explicit save is retained, including multiple picks on one photograph.
struct StoredColorMeasurement: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    let reading: ObjectColorReading
    let pointX: Double
    let pointY: Double
    let targetName: String
    let lighting: String

    init(reading: ObjectColorReading, pointX: Double, pointY: Double,
         targetName: String, lighting: String) throws {
        guard (0...1).contains(pointX), (0...1).contains(pointY),
              [reading.red, reading.green, reading.blue].allSatisfy({ (0...255).contains($0) }) else {
            throw CaptureStorageError.invalidSample
        }
        id = UUID()
        createdAt = Date()
        self.reading = reading
        self.pointX = pointX
        self.pointY = pointY
        self.targetName = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lighting = lighting.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ColorComparison {
    let previousCapture: SavedCapture
    let measurement: StoredColorMeasurement
    let redDelta: Int
    let greenDelta: Int
    let blueDelta: Int
    var maxDelta: Int { max(abs(redDelta), abs(greenDelta), abs(blueDelta)) }
}

enum CaptureHistory {
    /// Returns at most one earlier comparable reading per independent capture.
    /// A second tap on the same photograph is not a repeated acquisition.
    static func comparisons(for current: StoredColorMeasurement, in capture: SavedCapture,
                            records: [SavedCapture]) -> [ColorComparison] {
        let name = key(current.targetName)
        guard !name.isEmpty, current.reading.isPaired, current.reading.isStable == capture.isStable else { return [] }
        return records.compactMap { earlier -> ColorComparison? in
            guard earlier.id != capture.id, earlier.createdAt < capture.createdAt,
                  earlier.isDemo == capture.isDemo, earlier.device == capture.device,
                  earlier.camera == capture.camera, earlier.isStable == capture.isStable else { return nil }
            guard let match = earlier.measurements.last(where: {
                key($0.targetName) == name && $0.reading.isPaired &&
                $0.reading.method == current.reading.method && $0.reading.version == current.reading.version
            }) else { return nil }
            return ColorComparison(previousCapture: earlier, measurement: match,
                                   redDelta: current.reading.red - match.reading.red,
                                   greenDelta: current.reading.green - match.reading.green,
                                   blueDelta: current.reading.blue - match.reading.blue)
        }.sorted { $0.previousCapture.createdAt > $1.previousCapture.createdAt }
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
