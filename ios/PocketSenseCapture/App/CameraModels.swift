import Foundation

/// Camera driver reports around a RAW still. These observations do not measure
/// optical output, and their agreement cannot prove the LED spectrum was constant.
struct TorchEvidence: Codable, Hashable, Sendable {
    static let fixedLevel = 0.5
    let requestedLevel: Double
    let startActive: Bool
    let startLevel: Double
    var shutterActive: Bool?
    var shutterLevel: Double?
    var endActive: Bool?
    var endLevel: Double?
    var changedDuringCapture = false

    func matches(active: Bool?, level: Double?) -> Bool {
        guard let level, level.isFinite, (0...1).contains(level) else { return false }
        if requestedLevel == 0 { return active == false && level == 0 }
        // Small readback tolerance for driver rounding, in level units.
        return requestedLevel == Self.fixedLevel && active == true && abs(level - requestedLevel) <= 0.01
    }

    var isConsistent: Bool {
        !changedDuringCapture &&
        matches(active: startActive, level: startLevel) &&
        matches(active: shutterActive, level: shutterLevel) &&
        matches(active: endActive, level: endLevel)
    }
}

struct CameraFrame {
    let data: Data
    let exposureSeconds: Double?
    let iso: Double?
    let aperture: Double?
    let flashFired: Bool?       // EXIF flash bit 0; nil when missing.
    let flashResolved: Bool    // AVFoundation's per-capture resolved flash setting.
    let whiteBalance: String?  // EXIF mode, not proof of equal channel gains.
    let capturedAt: Date       // Local wall clock at the shutter callback, or processing if absent.
    let timestampSeconds: Double?  // Frame timestamp on the capture clock.
    let requestedExposureSeconds: Double?
    let requestedISO: Double?
    let requestedFlash: Bool
    let focalLengthMM: Double?
    let orientation: Int?
    let lensModel: String?
    var previewJPEG: Data? = nil   // Upright, sRGB preview of the processed photo from this shutter event.
    var torch: TorchEvidence? = nil
}

struct CameraPair {
    let ambient: CameraFrame
    let flash: CameraFrame
    let device: String
    let camera: String
    let controls: [String]
    let warnings: [String]
    // In a stable sequence 'flash' holds the continuous-light frame. Its
    // flash EXIF and torch observations remain separate, including on export.
    var ambientAfter: CameraFrame? = nil
    var isStable: Bool { ambientAfter != nil }
}
