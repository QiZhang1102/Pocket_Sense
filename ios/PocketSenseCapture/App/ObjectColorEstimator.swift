import CoreGraphics
import CoreImage
import Foundation
import ImageIO

private typealias Pixel = SIMD3<Float>

private enum ReadIssue: LocalizedError {
    case noPixels
    var errorDescription: String? { "无法读取这组原始照片或照片预览。请重新拍摄。" }
}

private let linearRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

private func byte(_ linear: Float) -> Int {
    guard linear.isFinite else { return 0 }
    let x = max(0, min(1, linear))
    let v = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
    return Int((v * 255).rounded())
}

private func peak(_ v: Pixel) -> Float { max(v.x, max(v.y, v.z)) }
private func luminance(_ v: Pixel) -> Float { 0.2126*v.x + 0.7152*v.y + 0.0722*v.z }

private struct Plane {
    let w: Int
    let h: Int
    let rgba: [Float]

    init(image: CGImage) throws {
        w = image.width
        h = image.height
        guard w > 0, h > 0, w <= 1200, h <= 1200 else { throw ReadIssue.noPixels }
        var buffer = [Float](repeating: 0, count: w * h * 4)
        let width = w, height = h
        let flags = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        try buffer.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: width, height: height,
                                    bitsPerComponent: 32, bytesPerRow: 16 * width, space: linearRGB,
                                    bitmapInfo: flags) else { throw ReadIssue.noPixels }
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // A decoder may produce an entirely transparent bitmap if decoding
        // failed. Do not present a fabricated black measurement in that case.
        let center = ((height / 2) * width + width / 2) * 4
        guard buffer[center + 3] > 0.9, buffer[center].isFinite,
              buffer[center+1].isFinite, buffer[center+2].isFinite else { throw ReadIssue.noPixels }
        rgba = buffer
    }

    init(rgb: [Float], w: Int, h: Int) {
        self.w = w
        self.h = h
        var values = [Float]()
        values.reserveCapacity(w * h * 4)
        for i in stride(from: 0, to: rgb.count, by: 3) {
            values.append(contentsOf: [rgb[i], rgb[i+1], rgb[i+2], 1])
        }
        rgba = values
    }

    func pixel(_ x: Int, _ y: Int) -> Pixel {
        let i = (y * w + x) * 4
        return Pixel(rgba[i], rgba[i+1], rgba[i+2])
    }

    func patch(x: Int, y: Int, radius: Int) -> Patch {
        var pixels: [Pixel] = []
        for j in max(0,y-radius)...min(h-1,y+radius) {
            for i in max(0,x-radius)...min(w-1,x+radius) {
                pixels.append(pixel(i,j))
            }
        }
        return Patch(pixels)
    }

    func preview() -> CGImage {
        var data = [UInt8](repeating: 255, count: w * h * 4)
        // This image and ROI sampling deliberately share exactly the same top-left raster.
        for p in stride(from: 0, to: data.count, by: 4) {
            for channel in 0..<3 { data[p+channel] = UInt8(byte(rgba[p+channel])) }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w*4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }
}

private struct Patch {
    let middle: Pixel
    let spread: Float
    let range: Float

    init(_ pixels: [Pixel]) {
        var median = Pixel.zero
        var range: Float = 0
        for c in 0..<3 {
            let sorted = pixels.map { $0[c] }.sorted()
            guard !sorted.isEmpty else { continue }
            let last = sorted.count - 1
            median[c] = sorted[last / 2]
            range = max(range, sorted[9 * last / 10] - sorted[last / 10])
        }
        middle = median
        self.range = range
        spread = range / max(0.04, peak(median))
    }
}

/// Scale each observation to the middle frame's nominal exposure, then
/// scale the isolated continuous light to a common 10 ms, ISO 100, f/2.
/// A fixed driver level still cannot specify optical power or object distance.
struct TorchScale {
    let beforeRatio: Float
    let afterRatio: Float
    let afterWeight: Float
    let displayGain: Float

    static let demo = TorchScale(beforeRatio: 1, afterRatio: 1, afterWeight: 0.5, displayGain: 1)

    private struct Issue: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    static func from(_ pair: CameraPair) throws -> TorchScale {
        guard let last = pair.ambientAfter else { throw Issue("缺少最后一张环境光照片。") }
        let on = pair.flash
        let frames = [pair.ambient, on, last]
        var exposure = [Double]()
        var times = [Double]()
        for (i, frame) in frames.enumerated() {
            guard let torch = frame.torch, torch.isConsistent,
                  torch.requestedLevel == (i == 1 ? TorchEvidence.fixedLevel : 0),
                  !frame.requestedFlash, !frame.flashResolved, frame.flashFired != true else {
                throw Issue("手机补光灯的开关或亮度与预期不符，请稍等片刻后重拍。")
            }
            guard frame.orientation == on.orientation, frame.lensModel == on.lensModel else {
                throw Issue("三张照片的方向或镜头记录有变化，请固定手机重拍。")
            }
            guard let t = frame.exposureSeconds, let iso = frame.iso, let n = frame.aperture,
                  [t,iso,n].allSatisfy({ $0.isFinite && $0 > 0 }) else {
                throw Issue("缺少逐帧实测曝光时间、ISO 或光圈。")
            }
            // Allow small EXIF rounding differences. A large setting change
            // can alter sensor gain or its noise floor despite EXIF scaling.
            guard let onTime = on.exposureSeconds, let onISO = on.iso, let onF = on.aperture,
                  abs(t/onTime - 1) <= 0.02, abs(iso/onISO - 1) <= 0.02,
                  abs(n/onF - 1) <= 0.005 else {
                throw Issue("三张照片的实测曝光参数不一致，请等相机稳定后重拍。")
            }
            guard let timestamp = frame.timestampSeconds, timestamp.isFinite else {
                throw Issue("无法核对三张照片实际拍摄的时间间隔。")
            }
            exposure.append(t * iso / (n*n))
            times.append(timestamp)
        }
        guard times[0] < times[1], times[1] < times[2], times[2]-times[0] < 8 else {
            throw Issue("三张照片时间顺序异常或间隔太长，请固定手机重拍。")
        }
        let gain = 0.25 / exposure[1]
        guard gain.isFinite, gain > 0, gain <= 128 else {
            throw Issue("曝光过低，难以分辨补光与噪声。")
        }
        return TorchScale(beforeRatio: Float(exposure[1]/exposure[0]), afterRatio: Float(exposure[1]/exposure[2]),
                          afterWeight: Float((times[1]-times[0])/(times[2]-times[0])), displayGain: Float(gain))
    }
}

private struct Offset {
    var x = 0, y = 0
    var reliable = false
    var conflictingEdges = false
}

/// Estimate translation from clipped edge responses. Scores compare the direction
/// of scene edges, so a brightness change alone does not become image motion.
private func alignment(_ a: Plane, _ f: Plane) -> Offset {
    let stride = max(2, max(f.w, f.h) / 115)
    let w = f.w / stride, h = f.h / stride
    guard w > 12, h > 12 else { return Offset() }
    func edges(_ p: Plane) -> [SIMD2<Float>] {
        var e = [SIMD2<Float>](repeating: .zero, count: w * h)
        func intensity(_ x: Int, _ y: Int) -> Float {
            let v = p.pixel(x * stride, y * stride)
            return log(max(0.01, luminance(v)))
        }
        for y in 1..<h-1 {
            for x in 1..<w-1 {
                let dx = intensity(x+1, y) - intensity(x-1, y)
                let dy = intensity(x, y+1) - intensity(x, y-1)
                let norm = sqrt(dx * dx + dy * dy)
                if norm > 0.08 { e[y*w+x] = SIMD2(dx, dy) / max(0.35, norm) }
            }
        }
        return e
    }
    let ae = edges(a), fe = edges(f)
    var results: [(dx: Int, dy: Int, score: Float)] = []
    var enoughStructure = false
    let limit = min(5, min(w, h) / 9), margin = limit + 1
    guard margin * 2 < w, margin * 2 < h else { return Offset() }
    for dy in -limit...limit {
        for dx in -limit...limit {
            var dot: Float = 0, aa: Float = 0, ff: Float = 0
            for y in Swift.stride(from: margin, to: h-margin, by: 2) {
                for x in Swift.stride(from: margin, to: w-margin, by: 2) {
                    let l = ae[(y+dy)*w+x+dx], r = fe[y*w+x]
                    aa += l.x*l.x+l.y*l.y; ff += r.x*r.x+r.y*r.y
                    dot += l.x*r.x+l.y*r.y
                }
            }
            let energy = min(aa, ff)
            if dx == 0 && dy == 0 { enoughStructure = energy > 7 }
            let score = energy > 7 ? dot / sqrt(aa * ff) : 0
            results.append((dx, dy, score))
        }
    }
    guard let best = results.max(by: { $0.score < $1.score }), best.score >= 0.46,
          abs(best.dx) < limit, abs(best.dy) < limit else { return Offset(conflictingEdges: enoughStructure) }
    let alternative = results.filter { abs($0.dx-best.dx) > 1 || abs($0.dy-best.dy) > 1 }
        .map(\.score).max() ?? 0
    guard best.score - alternative > 0.055 else { return Offset(conflictingEdges: enoughStructure) }
    return Offset(x: best.dx*stride, y: best.dy*stride, reliable: true)
}

private enum SampleMode {
    case flash
    case torch(after: Plane, offset: Offset, scale: TorchScale)
    case torchUnavailable
}

struct ObjectColorSample {
    let preview: CGImage
    private let flash: Plane
    private let ambient: Plane?
    private let exposureRatio: Float
    private let referenceGain: Float
    private let shift: Offset
    private let reason: String
    private let mode: SampleMode

    fileprivate init(_ f: Plane, _ a: Plane?, ratio: Float = 1, gain: Float = 1,
                     reason: String = "", mode: SampleMode = .flash) {
        flash = f
        ambient = a
        exposureRatio = ratio
        referenceGain = gain
        self.reason = reason
        self.mode = mode
        shift = a.map { alignment($0, f) } ?? Offset()
        preview = f.preview()
    }

    func estimate(at point: CGPoint) throws -> ObjectColorReading {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y)
        else { throw ReadIssue.noPixels }
        let x = Int((point.x * CGFloat(flash.w-1)).rounded())
        let y = Int((point.y * CGFloat(flash.h-1)).rounded())
        let r = max(2, Int((Double(min(flash.w, flash.h)) * 0.02).rounded()))
        let f = flash.patch(x: x, y: y, radius: r)
        switch mode {
        case .torch(let after, let secondShift, let scale):
            guard let ambient else { throw ReadIssue.noPixels }
            return estimateTorch(x: x, y: y, radius: r, patch: f, before: ambient,
                                 after: after, secondShift: secondShift, scale: scale)
        case .torchUnavailable:
            return torchPhoto(f.middle, reason: reason)
        case .flash:
            break
        }
        func reading(_ color: Pixel, paired: Bool, note: String) -> ObjectColorReading {
            ObjectColorReading(red: byte(color.x), green: byte(color.y), blue: byte(color.z),
                               method: paired ? "flash_difference" : "flash_photo", note: note)
        }
        func fallback(_ why: String) -> ObjectColorReading {
            reading(f.middle, paired: false, note: why + " 此色号取自单张照片。")
        }
        guard let ambient else { return fallback(reason) }
        if shift.conflictingEdges {
            return fallback("两帧的轮廓无法可靠对齐，请固定手机重拍。")
        }
        let ax = x + shift.x, ay = y + shift.y
        guard ax >= 0, ay >= 0, ax < ambient.w, ay < ambient.h else {
            return fallback("两帧在此处未重合，请选择靠近中间的位置。")
        }
        let a = ambient.patch(x: ax, y: ay, radius: r)
        if max(a.spread, f.spread) > 0.36 {
            return fallback("采样框内有多种颜色或亮斑，请点击色块内部。")
        }
        if !shift.reliable {
            // Untextured solid panels often provide no registration edges. Accept
            // only locally uniform surroundings; boundaries or type need a retap.
            let wideF = flash.patch(x: x, y: y, radius: 3 * r)
            let wideA = ambient.patch(x: ax, y: ay, radius: 3 * r)
            if max(wideF.spread, wideA.spread) > 0.30 {
                return fallback("两帧未能可靠对齐，请固定手机或选较大的纯色区域。")
            }
        }

        var deltas = [Pixel]()
        var candidates = 0
        for fy in max(0,y-r)...min(flash.h-1,y+r) {
            for fx in max(0,x-r)...min(flash.w-1,x+r) {
                let ai = fx+shift.x, aj = fy+shift.y
                guard ai >= 0, aj >= 0, ai < ambient.w, aj < ambient.h else { continue }
                candidates += 1
                let fp = flash.pixel(fx,fy), ap = ambient.pixel(ai,aj)
                // RGB clipping is a conservative output-space proxy, not a
                // direct measurement of saturated sensor photosites.
                guard peak(fp) < 0.98, peak(ap) < 0.98 else { continue }
                let d = fp - exposureRatio * ap
                let tolerance = max(0.006, 0.09 * peak(d))
                if min(d.x, min(d.y, d.z)) >= -tolerance { deltas.append(d) }
            }
        }
        guard deltas.count >= max(3, candidates * 7 / 10) else {
            return fallback("采样区存在高光或差分异常。请避开反光并保持位置。")
        }
        let difference = Patch(deltas)
        let d = difference.middle
        guard peak(d) > max(0.009, 0.09 * peak(f.middle)), difference.spread < 0.48 else {
            return fallback("闪光贡献太弱或区域不均匀，请靠近一点并避开反光。")
        }
        let color = d * referenceGain
        guard peak(color) < 1.1 else {
            return fallback("补偿后的样本过亮，请避开高光重新取样。")
        }
        let note = shift.reliable ? "已按曝光补偿并对齐两帧。保持距离和角度再拍可比较色号。"
                                  : "在均匀色块上按曝光补偿双拍。请保持相同位置、距离和角度。"
        return reading(color, paired: true, note: note)
    }

    private func torchPhoto(_ color: Pixel, reason: String, diagnostics: TorchDiagnostics? = nil) -> ObjectColorReading {
        ObjectColorReading(red: byte(color.x), green: byte(color.y), blue: byte(color.z),
                           method: "torch_photo", note: reason + " 此色号取自单张照片。",
                           torchDiagnostics: diagnostics)
    }

    private func estimateTorch(x: Int, y: Int, radius: Int, patch: Patch, before: Plane,
                               after: Plane, secondShift: Offset, scale: TorchScale) -> ObjectColorReading {
        var stats = TorchDiagnostics(afterWeight: Double(scale.afterWeight))
        func reject(_ why: String) -> ObjectColorReading {
            torchPhoto(patch.middle, reason: why, diagnostics: stats)
        }
        let offsets = [shift, secondShift]
        if offsets.contains(where: { $0.conflictingEdges }) {
            return reject("三张照片的轮廓对不上，请固定手机重拍。")
        }
        let aligned = offsets.allSatisfy(\.reliable)
        // When features are scarce, assume zero translation only inside a
        // larger uniform patch. The UI identifies this as an assumption.
        let stamp = aligned ? radius : radius * 3
        for (plane, offset) in [(before, shift), (flash, Offset()), (after, secondShift)] {
            let sx = x + offset.x, sy = y + offset.y
            guard (0..<plane.w).contains(sx), (0..<plane.h).contains(sy) else {
                return reject("此处超出三张照片的重合范围，请向内取色。")
            }
            let region = plane.patch(x: sx, y: sy, radius: stamp)
            if region.spread > 0.32 {
                return reject(aligned ? "选区内颜色不均匀，请避开文字和反光。"
                                      : "可对齐的轮廓太少，请固定手机并点选更大的纯色区域。")
            }
        }

        var differences = [Pixel]()
        var changes = [Float]()
        var total = 0
        for j in max(0,y-radius)...min(flash.h-1,y+radius) {
            for i in max(0,x-radius)...min(flash.w-1,x+radius) {
                total += 1
                let ux = i+shift.x, uy = j+shift.y, vx = i+secondShift.x, vy = j+secondShift.y
                guard (0..<before.w).contains(ux), (0..<before.h).contains(uy),
                      (0..<after.w).contains(vx), (0..<after.h).contains(vy) else { continue }
                let off1 = before.pixel(ux,uy), on = flash.pixel(i,j), off2 = after.pixel(vx,vy)
                // This clipping check is on rendered RGB, not individual sensor sites.
                guard [off1,on,off2].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite
                                                 && peak($0) < 0.98 && min($0.x, $0.y, $0.z) > -1 }) else { continue }
                let first = off1 * scale.beforeRatio
                let drift = off2 * scale.afterRatio - first
                let residual = on - (first + drift * scale.afterWeight)
                changes.append(max(abs(drift.x), abs(drift.y), abs(drift.z)))
                // Keep the signs, including negative values, to avoid selecting
                // only positive noise when the continuous source is too weak.
                differences.append(residual)
            }
        }
        stats.retained = Double(differences.count) / Double(total)
        guard differences.count >= 3, differences.count * 100 >= total * 85 else {
            return reject("高光或两侧画面缺失过多，请避开亮斑并选择靠近中间的位置。")
        }
        let result = Patch(differences)
        let delta = result.middle
        let change = changes.sorted()[changes.count / 2]
        let ambientDrift = change / max(0.001, peak(patch.middle))
        let contribution = max(0, min(1, luminance(delta) / max(0.0001, luminance(patch.middle))))
        stats.ambientDrift = Double(ambientDrift)
        stats.contribution = Double(contribution)
        if ambientDrift > 0.08 || change > 0.25 * max(0.002, peak(delta)) {
            return reject("拍摄前后光线或取景变化较大，请把外部光源和手机固定后重拍。")
        }
        // These signal, dispersion and sign cutoffs are engineering heuristics.
        // They do not estimate sensor SNR or certify color accuracy.
        if peak(delta) <= 0.0015 || contribution < 0.12 {
            return reject("手机补光占比太低，请减弱外部光源或靠近目标。")
        }
        if result.range > peak(delta) * 0.45 || min(delta.x, delta.y, delta.z) < -0.08 * peak(delta) {
            return reject("补光信号不均匀或出现异常，请靠稳手机并避开反光。")
        }
        var color = delta * scale.displayGain
        // A fixed smooth highlight shoulder retains brightness differences.
        // No white-patch guess, per-object brightness target or history is used.
        let high = peak(color)
        if high > 0.75 {
            let mapped = 1 - 0.0625 / (high - 0.5)
            color *= mapped / high
        }
        let note = aligned ? "已用补光前后的环境光估色。换光重拍时请保持距离和角度。"
                           : "轮廓较少，按同一位置的均匀色块估色。请保持距离和角度。"
        return ObjectColorReading(red: byte(color.x), green: byte(color.y), blue: byte(color.z),
                                  method: "torch_difference", note: note, torchDiagnostics: stats)
    }
}

enum ObjectColorEstimator {
    private static let context = CIContext(options: [.workingColorSpace: linearRGB, .cacheIntermediates: false])
    private static let maxEdge = 768

    /// Decode and downsample exactly once per pair, off the main thread. The
    /// established camera profile transforms to a display RGB estimate; this is
    /// not a device-to-reference calibration or recovery of surface reflectance.
    static func prepare(_ pair: CameraPair) throws -> ObjectColorSample {
        let f = pair.flash, a = pair.ambient
        let flashRAW = autoreleasepool { try? linearRAW(f) }
        let photo: Plane
        if let flashRAW { photo = flashRAW }
        else if let processed = f.previewJPEG, let raster = try? thumbnail(processed) { photo = raster }
        else { photo = try thumbnail(f.data) }

        if let after = pair.ambientAfter {
            func fallback(_ why: String) -> ObjectColorSample {
                ObjectColorSample(photo, nil, reason: why, mode: .torchUnavailable)
            }
            let scale: TorchScale
            do { scale = try TorchScale.from(pair) }
            catch { return fallback(error.localizedDescription) }
            guard let flashRAW,
                  let first = autoreleasepool(invoking: { try? linearRAW(a) }),
                  let last = autoreleasepool(invoking: { try? linearRAW(after) }) else {
                return fallback("这组照片缺少可解码的三帧 RAW。")
            }
            guard [first, last].allSatisfy({ $0.w == flashRAW.w && $0.h == flashRAW.h }) else {
                return fallback("三张照片的取景尺寸不一致。")
            }
            return ObjectColorSample(flashRAW, first, mode: .torch(after: last, offset: alignment(last, flashRAW), scale: scale))
        }
        guard let flashRAW, let ambientRAW = autoreleasepool(invoking: { try? linearRAW(a) }) else {
            return ObjectColorSample(photo, nil, reason: "此组未能解码两份线性 RAW。")
        }
        guard a.flashFired != true, !a.flashResolved, f.flashFired != false, f.flashResolved else {
            return ObjectColorSample(photo, nil, reason: "相机未确认预期的闪光次序。")
        }
        guard ambientRAW.w == flashRAW.w, ambientRAW.h == flashRAW.h,
              a.orientation == f.orientation || a.orientation == nil || f.orientation == nil else {
            return ObjectColorSample(photo, nil, reason: "两帧取景尺寸或方向不同。")
        }
        guard let fa = a.aperture, let ff = f.aperture,
              let ai = a.iso, let fi = f.iso, let at = a.exposureSeconds, let ft = f.exposureSeconds,
              [fa,ff,ai,fi,at,ft].allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return ObjectColorSample(photo, nil, reason: "缺少校正双拍所需的逐帧曝光参数。")
        }
        // In linear data the ambient response scales with t × ISO / N².
        // A short flash pulse is not proportional to the shutter duration;
        // normalize its isolated response by ISO only (same phone, fixed lens).
        let ratio = (ft / at) * (fi / ai) * pow(fa / ff, 2)
        guard ratio.isFinite, ratio > 0, ratio < 16 else {
            return ObjectColorSample(photo, nil, reason: "环境光帧需要过大的噪声放大。")
        }
        return ObjectColorSample(flashRAW, ambientRAW, ratio: Float(ratio), gain: Float(100 / fi))
    }

    private static func linearRAW(_ frame: CameraFrame) throws -> Plane {
        guard let filter = CIRAWFilter(imageData: frame.data, identifierHint: "dng") else { throw ReadIssue.noPixels }
        let longest = max(filter.nativeSize.width, filter.nativeSize.height)
        guard longest.isFinite, longest > 0 else { throw ReadIssue.noPixels }
        filter.scaleFactor = min(1, Float(maxEdge) / Float(longest))
        filter.exposure = 0
        filter.baselineExposure = 0
        filter.shadowBias = 0
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        filter.neutralChromaticity = CGPoint(x: 0.3127, y: 0.3290)
        if let orientation = frame.orientation, (1...8).contains(orientation),
           let exif = CGImagePropertyOrientation(rawValue: UInt32(orientation)) { filter.orientation = exif }
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
        if filter.isLuminanceNoiseReductionSupported { filter.luminanceNoiseReductionAmount = 0 }
        if filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0 }
        if filter.isContrastSupported { filter.contrastAmount = 0 }
        if filter.isDetailSupported { filter.detailAmount = 0 }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if #available(iOS 19.0, macOS 16.0, *), filter.isHighlightRecoverySupported {
            filter.isHighlightRecoveryEnabled = false
        }
        guard let decoded = filter.outputImage, !decoded.extent.isInfinite, !decoded.extent.isEmpty else {
            throw ReadIssue.noPixels
        }
        let size = max(decoded.extent.width, decoded.extent.height)
        let scale = min(1, CGFloat(maxEdge) / size)
        let out = scale < 0.995 ? decoded.transformed(by: .init(scaleX: scale, y: scale)) : decoded
        guard let image = context.createCGImage(out, from: out.extent.integral, format: .RGBAh, colorSpace: linearRGB) else {
            throw ReadIssue.noPixels
        }
        return try Plane(image: image)
    }

    private static func thumbnail(_ bytes: Data) throws -> Plane {
        guard let src = CGImageSourceCreateWithData(bytes as CFData, nil) else { throw ReadIssue.noPixels }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge
        ]
        guard var bitmap = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw ReadIssue.noPixels
        }
        // An embedded preview can be larger than a requested maximum on some
        // ImageIO decoders. Redraw at our memory bound before sampling it.
        if max(bitmap.width, bitmap.height) > maxEdge {
            let scale = Double(maxEdge) / Double(max(bitmap.width,bitmap.height))
            let w = max(1, Int(Double(bitmap.width) * scale)), h = max(1, Int(Double(bitmap.height) * scale))
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                    space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw ReadIssue.noPixels
            }
            c.draw(bitmap, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let scaled = c.makeImage() else { throw ReadIssue.noPixels }
            bitmap = scaled
        }
        return try Plane(image: bitmap)
    }

    static func demo(warmLight: Bool = false, stable: Bool = false) -> ObjectColorSample {
        if stable {
            return fromTorchPixels(before: ObjectColorFixture.torchPixels(phase: 0, warmLight: warmLight),
                                   on: ObjectColorFixture.torchPixels(phase: 1, warmLight: warmLight),
                                   after: ObjectColorFixture.torchPixels(phase: 2, warmLight: warmLight),
                                   width: ObjectColorFixture.width, height: ObjectColorFixture.height)
        }
        return fromLinearPixels(ambient: ObjectColorFixture.pixels(flash: false, warmLight: warmLight),
                                flash: ObjectColorFixture.pixels(flash: true, warmLight: warmLight),
                                width: ObjectColorFixture.width, height: ObjectColorFixture.height)
    }

    static func fromTorchPixels(before: [Float], on: [Float], after: [Float], width: Int, height: Int,
                                scale: TorchScale = .demo) -> ObjectColorSample {
        let first = Plane(rgb: before, w: width, h: height)
        let lit = Plane(rgb: on, w: width, h: height)
        let last = Plane(rgb: after, w: width, h: height)
        return ObjectColorSample(lit, first, mode: .torch(after: last, offset: alignment(last, lit), scale: scale))
    }

    static func fromLinearPixels(ambient: [Float], flash: [Float], width: Int, height: Int,
                                 exposureRatio: Float = 1, referenceGain: Float = 1) -> ObjectColorSample {
        let a = Plane(rgb: ambient, w: width, h: height), f = Plane(rgb: flash, w: width, h: height)
        return ObjectColorSample(f, a, ratio: exposureRatio, gain: referenceGain)
    }
}
