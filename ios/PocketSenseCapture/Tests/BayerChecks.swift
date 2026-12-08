import Foundation

/// End-to-end synthetic DNG decoding, including real Core Image rendering.
/// The shutter records below describe the synthetic files made by check_bayer.py.
@main struct BayerChecks {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var baseline: [ObjectColorReading] = []
        for light in ["cool", "warm", "bright"] {
            let shutter = light == "bright" ? 0.005 : 0.01
            func frame(_ role: String, _ time: Double) throws -> CameraFrame {
                let url = folder.appendingPathComponent(light + "-" + role + ".dng")
                let active = role == "torch"
                let level = active ? TorchEvidence.fixedLevel : 0
                let evidence = TorchEvidence(requestedLevel: level, startActive: active, startLevel: level,
                                             shutterActive: active, shutterLevel: level,
                                             endActive: active, endLevel: level)
                return CameraFrame(data: try Data(contentsOf: url), exposureSeconds: shutter, iso: 100,
                                   aperture: 2, flashFired: false, flashResolved: false, whiteBalance: "fixed",
                                   capturedAt: Date(), timestampSeconds: time, requestedExposureSeconds: shutter,
                                   requestedISO: 100, requestedFlash: false, focalLengthMM: 6, orientation: 1,
                                   lensModel: "synthetic", torch: evidence)
            }
            let sequence = try CameraPair(ambient: frame("before", 1), flash: frame("torch", 1.3),
                                          device: "synthetic", camera: "test", controls: [], warnings: [],
                                          ambientAfter: frame("after", 2))
            let sample = try ObjectColorEstimator.prepare(sequence)
            let colors = try [0.5, 0.2, 0.72].map { try sample.estimate(at: CGPoint(x: $0, y: 0.44)) }
            for color in colors { precondition(color.isStable, color.note) }
            precondition(colors[1].green - colors[0].green > 30)
            precondition(colors[2].blue - colors[2].red > 25)
            if baseline.isEmpty { baseline = colors }
            for (current, initial) in zip(colors, baseline) {
                let difference = max(abs(current.red-initial.red), abs(current.green-initial.green),
                                     abs(current.blue-initial.blue))
                precondition(difference <= 3, "Unexpected drift in a synthetic Bayer input.")
            }
            print(light, colors.map(\.hex))
        }
    }
}
