import Foundation

struct TorchDiagnostics: Codable, Hashable, Sendable {
    var contribution: Double?
    var ambientDrift: Double?
    var retained: Double?
    var afterWeight: Double?
}

struct ObjectColorReading: Codable, Hashable, Sendable {
    static let algorithmVersion = 1
    let version: Int
    let red: Int
    let green: Int
    let blue: Int
    let hex: String
    let method: String
    let note: String
    let isPaired: Bool
    let torchDiagnostics: TorchDiagnostics?
    var isStable: Bool { method == "torch_difference" }

    init(red: Int, green: Int, blue: Int, method: String, note: String,
         torchDiagnostics: TorchDiagnostics? = nil) {
        self.version = Self.algorithmVersion
        self.red = red
        self.green = green
        self.blue = blue
        self.hex = String(format: "#%02X%02X%02X", red, green, blue)
        self.method = method
        self.isPaired = method == "flash_difference" || method == "torch_difference"
        self.torchDiagnostics = torchDiagnostics
        self.note = note
    }
}

/// A flat, three-ink carton under two modelled lights. RGB values are linear
/// sRGB intensities, stored top-to-bottom. Export and preview share this source.
enum ObjectColorFixture {
    static let width = 256
    static let height = 192

    static func pixels(flash: Bool, warmLight: Bool) -> [Float] {
        render(flash: flash, warmLight: warmLight)
    }

    // At equal time intervals the midpoint of the two off frames is the
    // ambient contribution to the middle frame. The dark patch doubles as
    // a test for the low intensities found on matte keycaps.
    static func torchPixels(phase: Int, warmLight: Bool) -> [Float] {
        render(flash: phase == 1, warmLight: warmLight, torchPhase: phase)
    }

    private static func render(flash: Bool, warmLight: Bool, torchPhase: Int? = nil) -> [Float] {
        var light = warmLight ? SIMD3<Float>(0.72, 0.42, 0.24) : SIMD3<Float>(0.29, 0.49, 0.72)
        if let torchPhase { light *= 1 + Float(torchPhase - 1) * 0.01 }
        var pixels = [Float]()
        pixels.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let u = Float(x) / Float(width)
                let v = Float(y) / Float(height)
                let ink: SIMD3<Float>
                if u < 0.12 || u > 0.88 || v < 0.13 || v > 0.87 {
                    ink = SIMD3(0.26, 0.29, 0.27)
                } else if u < 0.22 {
                    ink = torchPhase == nil ? SIMD3(0.032, 0.042, 0.037) : SIMD3(0.02843, 0.02315, 0.015996)
                } else if u > 0.76 {
                    ink = SIMD3(0.53, 0.51, 0.44)
                } else if v < 0.29 {
                    ink = SIMD3(0.048, 0.19, 0.15)
                } else if v > 0.66 && v < 0.78 && u > 0.60 && Int(u * 280) % 3 == 0 {
                    ink = SIMD3(repeating: 0.025)
                } else {
                    ink = SIMD3(0.21, 0.075, 0.033)
                }
                let value = ink * light + (flash ? ink : .zero)
                pixels.append(contentsOf: [value.x, value.y, value.z])
            }
        }
        return pixels
    }
}
