import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum ObjectColorChecks {
    static func main() throws {
        let center = CGPoint(x: 0.5, y: 0.5)
        let cool = ObjectColorEstimator.demo(warmLight: false), warm = ObjectColorEstimator.demo(warmLight: true)
        let c = try cool.estimate(at: center), w = try warm.estimate(at: center)
        precondition(c.isPaired && w.isPaired && c.hex == w.hex)
        precondition(c.red == 126 && c.green == 77 && c.blue == 51)
        let legacy = Data("""
        {"version":1,"red":126,"green":77,"blue":51,"hex":"#7E4D33","method":"flash_difference","note":"","isPaired":true}
        """.utf8)
        let old = try JSONDecoder().decode(ObjectColorReading.self, from: legacy)
        precondition(old.hex == c.hex && old.isPaired && !old.isStable && old.torchDiagnostics == nil)
        let lightPanel = try warm.estimate(at: CGPoint(x: 0.81, y: 0.5))
        let darkPanel = try warm.estimate(at: CGPoint(x: 0.17, y: 0.5))
        precondition(lightPanel.isPaired && darkPanel.isPaired && lightPanel.red - darkPanel.red > 100)
        let ambient = ObjectColorFixture.pixels(flash: false, warmLight: true)
        let flash = ObjectColorFixture.pixels(flash: true, warmLight: true)
        // Simulate the reported 31× reduction of ambient light sensitivity in the
        // flash frame. Its short pulse does not scale with shutter duration.
        let ratio: Float = (1.07 / 8.33) * (50.0 / 200.0)
        var reduced = flash
        for i in reduced.indices { reduced[i] = (flash[i] - ambient[i]) * 0.5 + ambient[i] * ratio }
        let scaled = ObjectColorEstimator.fromLinearPixels(ambient: ambient, flash: reduced,
            width: ObjectColorFixture.width, height: ObjectColorFixture.height,
            exposureRatio: ratio, referenceGain: 2)
        let restored = try scaled.estimate(at: center)
        precondition(restored.isPaired && restored.hex == c.hex)
        // The tap is near a panel edge. Translate the ambient photo so sampling
        // the same pixel index would now select a different printed ink.
        func translatedAmbient(dx: Int) -> [Float] {
            var out = ambient
            for y in 0..<ObjectColorFixture.height {
                for x in 0..<ObjectColorFixture.width {
                    let other = min(ObjectColorFixture.width - 1, max(0, x-dx))
                    for k in 0..<3 {
                        out[(y*ObjectColorFixture.width+x)*3+k] = ambient[(y*ObjectColorFixture.width+other)*3+k]
                    }
                }
            }
            return out
        }
        let smallMove = ObjectColorEstimator.fromLinearPixels(ambient: translatedAmbient(dx: 6), flash: flash,
            width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        let tracked = try smallMove.estimate(at: CGPoint(x: 0.245, y: 0.5))
        precondition(tracked.isPaired && tracked.hex == c.hex)
        let largeMove = ObjectColorEstimator.fromLinearPixels(ambient: translatedAmbient(dx: 66), flash: flash,
            width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        let rejected = try largeMove.estimate(at: center)
        precondition(!rejected.isPaired)
        let weak = ObjectColorEstimator.fromLinearPixels(ambient: ambient, flash: ambient,
            width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        let weakReading = try weak.estimate(at: center)
        precondition(!weakReading.isPaired)
        let saturated = ObjectColorEstimator.fromLinearPixels(ambient: ambient,
            flash: .init(repeating: 1, count: ambient.count), width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        let bright = try saturated.estimate(at: center)
        precondition(!bright.isPaired)
        do {
            _ = try warm.estimate(at: CGPoint(x: -1, y: 1))
            fatalError("Out-of-bounds taps must be rejected")
        } catch {}
        // Exercise the ImageIO/CG raster orientation and explicit single-photo fallback.
        let thumb = NSMutableData()
        let dest = CGImageDestinationCreateWithData(thumb, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, warm.preview, nil)
        precondition(CGImageDestinationFinalize(dest))
        func frame(_ on: Bool) -> CameraFrame {
            CameraFrame(data: Data([0]), exposureSeconds: 0.01, iso: 100, aperture: 2,
                        flashFired: on, flashResolved: on, whiteBalance: nil, capturedAt: Date(),
                        timestampSeconds: nil, requestedExposureSeconds: nil, requestedISO: nil,
                        requestedFlash: on, focalLengthMM: nil, orientation: 1, lensModel: nil,
                        previewJPEG: thumb as Data)
        }
        let pair = CameraPair(ambient: frame(false), flash: frame(true), device: "test", camera: "test",
                              controls: [], warnings: [])
        let fallback = try ObjectColorEstimator.prepare(pair)
        let top = try fallback.estimate(at: CGPoint(x: 0.50, y: 0.20))
        let middle = try fallback.estimate(at: center)
        precondition(!top.isPaired && top.green > top.red && middle.red > middle.green)
        print("Object-color checks passed: two illuminants, gray lightness, exposure mismatch, translation, weak/clipped/motion fallback, bounds, stored preview orientation.")
        try checkTorch(misaligned: translatedAmbient(dx: 66), thumbnail: thumb as Data)
    }

    private static func checkTorch(misaligned: [Float], thumbnail: Data) throws {
        let center = CGPoint(x: 0.5, y: 0.5)
        let key = CGPoint(x: 0.17, y: 0.5)
        for warm in [true, false] {
            let sample = ObjectColorEstimator.demo(warmLight: warm, stable: true)
            let c = try sample.estimate(at: center)
            let k = try sample.estimate(at: key)
            let l = try sample.estimate(at: CGPoint(x: 0.81, y: 0.50))
            precondition(c.isStable && c.isPaired && c.hex == "#7E4D33")
            precondition(k.isStable && k.hex == "#2F2A22" && l.isStable && l.red > k.red + 100)
            precondition(c.torchDiagnostics?.retained == 1 && c.torchDiagnostics?.afterWeight == 0.5)
        }
        let moved = ObjectColorEstimator.fromTorchPixels(
            before: ObjectColorFixture.torchPixels(phase: 0, warmLight: true),
            on: ObjectColorFixture.torchPixels(phase: 1, warmLight: true), after: misaligned,
            width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        let motion = try moved.estimate(at: center)
        precondition(motion.method == "torch_photo" && !motion.isPaired)

        func frame(_ level: Double, time: Double, duration: Double = 0.005, iso: Double = 100) -> CameraFrame {
            let lit = level > 0
            let evidence = TorchEvidence(requestedLevel: level, startActive: lit, startLevel: level,
                                         shutterActive: lit, shutterLevel: level, endActive: lit, endLevel: level)
            return CameraFrame(data: Data([0]), exposureSeconds: duration, iso: iso, aperture: 2,
                               flashFired: false, flashResolved: false, whiteBalance: nil, capturedAt: Date(),
                               timestampSeconds: time, requestedExposureSeconds: duration, requestedISO: iso,
                               requestedFlash: false, focalLengthMM: nil, orientation: 1, lensModel: nil,
                               previewJPEG: thumbnail, torch: evidence)
        }
        func pair(_ last: CameraFrame) -> CameraPair {
            CameraPair(ambient: frame(0, time: 5, duration: 0.00505), flash: frame(0.5, time: 5.25),
                       device: "test", camera: "test", controls: [], warnings: [], ambientAfter: last)
        }
        let valid = pair(frame(0, time: 6, iso: 99))
        let scale = try TorchScale.from(valid)
        precondition(scale.afterWeight == 0.25 && scale.displayGain == 2)
        var changingLED = frame(0, time: 6)
        changingLED.torch?.changedDuringCapture = true
        for last in [frame(0.5, time: 6), changingLED, frame(0, time: 5), frame(0, time: 6, iso: 125)] {
            precondition((try? TorchScale.from(pair(last))) == nil)
        }
        let jpegOnly = try ObjectColorEstimator.prepare(valid).estimate(at: center)
        precondition(jpegOnly.method == "torch_photo" && !jpegOnly.isPaired)

        func gray(_ a: Float, _ b: Float, _ c: Float, scale: TorchScale = .demo) throws -> ObjectColorReading {
            func pixels(_ v: Float) -> [Float] { Array(repeating: v, count: 32 * 32 * 3) }
            return try ObjectColorEstimator.fromTorchPixels(before: pixels(a), on: pixels(b), after: pixels(c),
                                                            width: 32, height: 32, scale: scale).estimate(at: center)
        }
        // The middle photo fell 25% of the way between off frames. Restore
        // the same swatch despite unequal timing and half the exposure.
        let fixed = try gray(0.14, 0.34, 0.14)
        let skewed = try gray(0.07 * 1.01, 0.173, 0.082 * 0.99, scale: scale)
        precondition(fixed.isStable && skewed.isStable && fixed.hex == skewed.hex)
        let drift = try gray(0.14, 0.38, 0.26)
        let weak = try gray(0.14, 0.15, 0.14)
        let clipped = try gray(0.18, 1, 0.18)
        precondition(!drift.isPaired && (drift.torchDiagnostics?.ambientDrift ?? 0) > 0.08)
        precondition(!weak.isPaired && (weak.torchDiagnostics?.contribution ?? 1) < 0.12)
        precondition(!clipped.isPaired && clipped.torchDiagnostics?.retained == 0)
        let bright = try gray(0.01, 0.50, 0.01, scale: scale)
        let brighter = try gray(0.01, 0.70, 0.01, scale: scale)
        precondition(bright.isStable && brighter.isStable && bright.red < brighter.red && brighter.red < 255)
        print("Continuous-light checks passed: two illuminants, dark key, exposure and time scaling, highlight rolloff, torch evidence, motion, drift, weak light, clipping and decode fallback.")
    }
}
