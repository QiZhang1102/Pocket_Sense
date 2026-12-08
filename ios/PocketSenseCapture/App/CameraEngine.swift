// Sensor originals and per-frame observations. All session operations share a serial queue.
import AVFoundation
import Combine
import Darwin
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

private struct CaptureIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class PairInProgress {
    typealias Completion = (Result<CameraPair, Error>) -> Void
    let completion: Completion
    let stable: Bool
    let oldExposure: AVCaptureDevice.ExposureMode
    let oldWhiteBalance: AVCaptureDevice.WhiteBalanceMode
    let oldFocus: AVCaptureDevice.FocusMode
    var controls: [String] = []
    var requestedSeconds: Double?
    var requestedISO: Double?
    var requestID: Int64?
    var requestedFlash = false
    var shutterDate: Date?
    var pendingFrame: CameraFrame?
    var pendingProcessed: Data?
    var frames: [(raw: CameraFrame, processed: Data?)] = []
    var torch: TorchEvidence?
    var torchObservers: [NSKeyValueObservation] = []
    var warnings: [String] = []

    init(device: AVCaptureDevice, stable: Bool, completion: @escaping Completion) {
        self.completion = completion
        self.stable = stable
        oldExposure = device.exposureMode
        oldWhiteBalance = device.whiteBalanceMode
        oldFocus = device.focusMode
    }
}

final class CameraEngine: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    @Published private(set) var status = "打开相机以检查本机采集能力"
    @Published private(set) var capabilities: [String] = []
    @Published private(set) var canCapture = false
    @Published private(set) var canCaptureStable = false
    @Published private(set) var isCapturing = false
    @Published private(set) var needsSettings = false

    private let queue = DispatchQueue(label: "org.pocketsense.sample.camera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var pair: PairInProgress?
    private var wantsCamera = false
    private var authorizing = false
    private var tokens: [NSObjectProtocol] = []

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.interruptionEndedNotification,
                     AVCaptureSession.runtimeErrorNotification] {
            let token = center.addObserver(forName: name, object: session, queue: nil) { [weak self] note in
                self?.queue.async { [weak self] in self?.handleNotification(note) }
            }
            tokens.append(token)
        }
        tokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                          object: nil, queue: nil) { [weak self] _ in self?.stop() })
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    func start() {
        queue.async {
            self.wantsCamera = true
            self.startAuthorizedSession()
        }
    }

    func stop() {
        queue.async {
            self.wantsCamera = false
            self.fail("采集已暂停，请保持取景稳定后重拍。")
            if self.session.isRunning { self.session.stopRunning() }
            self.publish("相机已暂停")
        }
    }

    func cancelCapture() {
        queue.async { self.fail("已取消本次采集。") }
    }

    private func startAuthorizedSession() {
        guard wantsCamera else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard !authorizing else { return }
            authorizing = true
            publish("等待相机权限")
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                self?.queue.async { [weak self] in
                    self?.authorizing = false
                    self?.startAuthorizedSession()
                }
            }
            return
        case .restricted, .denied:
            publish("相机权限不可用，请在系统设置中检查。", settings: true)
            return
        case .authorized: break
        @unknown default:
            publish("系统未提供可用的相机权限。")
            return
        }

        do {
            if device == nil { try configure() }
            if !session.isRunning { session.startRunning() }
            if pair == nil {
                publish(supportsPair || supportsStable
                        ? "对准想测的颜色，采集结束前保持手机稳定"
                        : "当前主摄无法完成受控 RAW 采集。")
            }
        } catch { publish(error.localizedDescription) }
    }

    private func configure() throws {
        guard let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CaptureIssue("未发现后置广角主摄。请在 iPhone 真机上使用采集模式。")
        }
        let input = try AVCaptureDeviceInput(device: wide)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        guard session.canAddInput(input) else { throw CaptureIssue("系统未能连接后置主摄。") }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw CaptureIssue("系统未能连接照片输出。")
        }
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .speed  // Required for Bayer RAW.
        device = wide
    }

    private var bayer: OSType? {
        output.availableRawPhotoPixelFormatTypes.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat)
    }

    private var supportsPair: Bool {
        device?.hasFlash == true && bayer != nil &&
        output.supportedFlashModes.contains(.off) && output.supportedFlashModes.contains(.on)
    }

    private var supportsStable: Bool {
        guard let device else { return false }
        return bayer != nil && output.supportedFlashModes.contains(.off) &&
            device.hasTorch && device.isTorchModeSupported(.off) && device.isTorchModeSupported(.on) &&
            device.isExposureModeSupported(.custom) && device.isWhiteBalanceModeSupported(.locked) &&
            device.isFocusModeSupported(.locked)
    }

    private func publish(_ message: String, settings: Bool = false, allowCapture: Bool = true) {
        let busy = pair != nil
        let ready = allowCapture && wantsCamera && !busy && session.isRunning && !session.isInterrupted
        let pairReady = ready && supportsPair
        let stableReady = ready && supportsStable
        var list: [String] = []
        if let device {
            let flash = output.supportedFlashModes.contains(.on) && device.hasFlash
            list = [
                bayer == nil ? "Bayer RAW · 不支持" : "Bayer RAW · 可用",
                output.isAppleProRAWSupported ? "ProRAW · 支持，单独区分" : "ProRAW · 不支持",
                flash ? "闪光灯 · 支持强制触发" : "闪光灯 · 不支持强制触发",
                supportsStable ? "连续补光 · 可请求三帧采集" : "连续补光三帧 · 本机配置不支持",
                device.isExposureModeSupported(.custom) ? "曝光 / ISO · 可手动设置" :
                    (device.isExposureModeSupported(.locked) ? "曝光 · 支持锁定" : "曝光 · 无锁定"),
                device.isWhiteBalanceModeSupported(.locked) ? "白平衡 · 支持锁定" : "白平衡 · 无锁定",
                device.isFocusModeSupported(.locked) ? "焦点 · 支持锁定" : "焦点 · 无锁定"
            ]
        }
        DispatchQueue.main.async {
            self.status = message
            self.capabilities = list
            self.canCapture = pairReady
            self.canCaptureStable = stableReady
            self.isCapturing = busy
            self.needsSettings = settings
        }
    }

    private func handleNotification(_ note: Notification) {
        guard wantsCamera else { return }
        switch note.name {
        case AVCaptureSession.interruptionEndedNotification:
            startAuthorizedSession()
        case AVCaptureSession.wasInterruptedNotification:
            fail("相机被系统暂时中断，请重拍。")
            publish("相机被系统暂时中断", allowCapture: false)
        default:
            let message = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "相机运行出错"
            fail(message)
            if let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError,
               error.code == AVError.Code.mediaServicesWereReset.rawValue {
                startAuthorizedSession()
            } else {
                publish("相机运行出错，重新打开相机可再试一次。", allowCapture: false)
            }
        }
    }

    func capturePair(stable: Bool = false, completion: @escaping (Result<CameraPair, Error>) -> Void) {
        queue.async {
            guard let device = self.device, self.wantsCamera, self.session.isRunning, !self.session.isInterrupted,
                  (stable ? self.supportsStable : self.supportsPair), self.pair == nil else {
                DispatchQueue.main.async { completion(.failure(CaptureIssue("当前相机尚未准备好进行所选模式的采集。"))) }
                return
            }
            let trial = PairInProgress(device: device, stable: stable, completion: completion)
            self.pair = trial
            self.publish("正在锁定拍摄参数，请保持手机稳定")
            self.queue.asyncAfter(deadline: .now() + 25) { [weak self, weak trial] in
                guard let self, let trial, self.pair === trial else { return }
                self.fail("拍摄等待超时，请重拍。")
            }
            do { try self.lockControls(device, trial) }
            catch { self.finish(.failure(error)) }
        }
    }

    private func lockControls(_ device: AVCaptureDevice, _ trial: PairInProgress) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        let group = DispatchGroup()
        if trial.stable {
            guard device.isTorchAvailable else { throw CaptureIssue("连续补光暂不可用，待手机降温后重试。") }
            device.torchMode = .off
            trial.controls.append("环境光、固定档位持续补光、环境光。三帧均请求关闭拍照闪光灯。")
            let format = device.activeFormat
            let iso = min(max(Float(100), format.minISO), format.maxISO)
            let ambientSeconds = device.exposureDuration.seconds * Double(device.iso) / Double(iso)
            guard ambientSeconds.isFinite, ambientSeconds > 0 else {
                throw CaptureIssue("等待相机测光稳定后重试。")
            }
            // A common indoor target helps repeated captures. Shorten in bright
            // scenes to leave headroom for added light, then freeze all three.
            let target = CMTime(seconds: min(1.0 / 120, 0.6 * ambientSeconds), preferredTimescale: 1_000_000_000)
            let duration = CMTimeMinimum(format.maxExposureDuration, CMTimeMaximum(format.minExposureDuration, target))
            trial.requestedSeconds = duration.seconds
            trial.requestedISO = Double(iso)
            trial.controls.append("三帧使用同一次手动曝光与 ISO 请求")
            group.enter()
            device.setExposureModeCustom(duration: duration, iso: iso) { _ in group.leave() }
        } else {
            // iOS may override exposure for still flash. Match its measured value.
            trial.controls.append("先拍闪光帧，以实际曝光记录设置环境光帧")
        }

        if device.isFocusModeSupported(.locked) {
            trial.controls.append("请求锁定当前焦点")
            group.enter()
            device.setFocusModeLocked(lensPosition: AVCaptureDevice.currentLensPosition) { _ in group.leave() }
        } else { trial.controls.append("本机不支持锁定焦点") }

        if device.isWhiteBalanceModeSupported(.locked) {
            trial.controls.append("请求锁定当前白平衡")
            group.enter()
            device.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains) { _ in group.leave() }
        } else { trial.controls.append("本机不支持锁定白平衡") }

        group.notify(queue: queue) { [weak self, weak trial] in
            guard let self, let trial, self.pair === trial else { return }
            if trial.stable { self.prepareTorchFrame(trial) }
            else { self.captureFrame(flash: true, trial) }
        }
    }

    private func matchAmbientExposure(to flash: CameraFrame, in trial: PairInProgress) {
        guard let device, device.isExposureModeSupported(.custom),
              let seconds = flash.exposureSeconds, let iso = flash.iso else {
            trial.warnings.append("无法按闪光帧实测值设置环境曝光，请核对两帧记录。")
            captureFrame(flash: false, trial)
            return
        }
        let format = device.activeFormat
        let duration = CMTimeMinimum(format.maxExposureDuration, CMTimeMaximum(format.minExposureDuration,
            CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)))
        let targetISO = min(max(Float(iso), format.minISO), format.maxISO)
        guard duration.isNumeric, duration.seconds > 0, targetISO.isFinite else {
            trial.warnings.append("相机无法表达闪光帧的曝光设置，环境光帧沿用当前设置。")
            captureFrame(flash: false, trial)
            return
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            trial.requestedSeconds = duration.seconds
            trial.requestedISO = Double(targetISO)
            trial.controls.append("环境光帧请求沿用闪光帧实测曝光时间和 ISO")
            if abs(duration.seconds - seconds) > seconds * 0.001 || abs(Double(targetISO) - iso) > iso * 0.001 {
                trial.warnings.append("闪光帧的曝光超出本机手动范围，已记录最接近的可请求设置。")
            }
            device.setExposureModeCustom(duration: duration, iso: targetISO) { [weak self, weak trial] _ in
                self?.queue.async { [weak self, weak trial] in
                    guard let self, let trial, self.pair === trial, trial.requestID == nil else { return }
                    self.captureFrame(flash: false, trial)
                }
            }
            // A missing settings callback should not discard the first image.
            queue.asyncAfter(deadline: .now() + 2) { [weak self, weak trial] in
                guard let self, let trial, self.pair === trial, trial.requestID == nil else { return }
                trial.warnings.append("环境曝光设置尚未得到回调确认，请以文件内曝光参数为准。")
                self.captureFrame(flash: false, trial)
            }
        } catch {
            trial.warnings.append("锁定环境曝光失败，已沿用当前曝光。")
            captureFrame(flash: false, trial)
        }
    }

    private func prepareTorchFrame(_ trial: PairInProgress) {
        guard let device, session.isRunning, !session.isInterrupted, supportsStable else {
            fail("相机配置发生变化，请重新采集。")
            return
        }
        let on = trial.frames.count == 1
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if on {
                guard device.isTorchAvailable else { throw CaptureIssue("补光灯暂不可用，请待手机降温后重试。") }
                try device.setTorchModeOn(level: Float(TorchEvidence.fixedLevel))
            } else {
                device.torchMode = .off
            }
        } catch {
            fail("无法切换补光档位。\(error.localizedDescription)")
            return
        }
        if on {
            queue.asyncAfter(deadline: .now() + 6) { [weak self, weak trial] in
                guard let self, let trial, self.pair === trial, trial.frames.count == 1 else { return }
                self.fail("补光帧等待超时，请重新采集。")
            }
        }
        // Allow sensor buffers and light switching to settle before issuing a
        // still. This delay alone is not evidence of the actual shutter state.
        queue.asyncAfter(deadline: .now() + (on ? 0.25 : 0.15)) { [weak self, weak trial] in
            guard let trial else { return }
            self?.captureSettledFrame(trial, retries: 5)
        }
    }

    private func captureSettledFrame(_ trial: PairInProgress, retries: Int) {
        guard pair === trial, let device else { return }
        let on = trial.frames.count == 1
        let observed = TorchEvidence(requestedLevel: on ? TorchEvidence.fixedLevel : 0,
                                     startActive: device.isTorchActive, startLevel: Double(device.torchLevel))
        guard observed.matches(active: observed.startActive, level: observed.startLevel),
              device.exposureMode == .custom, device.whiteBalanceMode == .locked, device.focusMode == .locked else {
            guard retries > 0 else {
                fail("补光档位或拍摄参数未稳定。请保持手机静止，稍后重试。")
                return
            }
            queue.asyncAfter(deadline: .now() + 0.1) { [weak self, weak trial] in
                guard let trial else { return }
                self?.captureSettledFrame(trial, retries: retries - 1)
            }
            return
        }
        trial.torch = observed
        captureFrame(flash: false, trial)
    }

    // Watch for reported short drops between the shutter callbacks, e.g. due
    // to thermal throttling. Associate each observation with one request only.
    private func watchTorch(_ device: AVCaptureDevice, trial: PairInProgress, requestID: Int64) {
        let changed = { [weak self, weak trial] in
            self?.queue.async { [weak trial] in
                guard let trial, trial.requestID == requestID else { return }
                trial.torch?.changedDuringCapture = true
            }
        }
        guard let evidence = trial.torch else { return }
        trial.torchObservers = [
            device.observe(\.isTorchActive, options: [.initial, .new]) { _, change in
                if change.newValue != evidence.startActive { changed() }
            },
            device.observe(\.torchLevel, options: [.initial, .new]) { _, change in
                if !evidence.matches(active: evidence.startActive, level: change.newValue.map(Double.init)) { changed() }
            }
        ]
    }

    private func captureFrame(flash: Bool, _ trial: PairInProgress) {
        guard let raw = bayer, let device, session.isRunning, !session.isInterrupted,
              let connection = output.connection(with: .video), connection.isActive, connection.isEnabled,
              device.videoZoomFactor == 1, connection.videoScaleAndCropFactor == 1,
              output.supportedFlashModes.contains(flash ? .on : .off) else {
            fail("RAW、镜头或闪光配置发生变化，请使用 1× 后置主摄重拍。")
            return
        }
        if flash && !device.isFlashAvailable {
            fail("闪光灯暂时不可用，待设备恢复后重拍。")
            return
        }
        let previewCodec = [AVVideoCodecType.jpeg, .hevc].first(where: output.availablePhotoCodecTypes.contains)
        let previewFormat: [String: Any]? = previewCodec.map { [AVVideoCodecKey: $0] }
        let request = AVCapturePhotoSettings(rawPixelFormatType: raw, processedFormat: previewFormat)
        request.photoQualityPrioritization = .speed
        request.flashMode = flash ? .on : .off
        if output.isAutoRedEyeReductionSupported { request.isAutoRedEyeReductionEnabled = false }
        trial.requestedFlash = flash
        trial.requestID = request.uniqueID
        trial.pendingFrame = nil
        trial.pendingProcessed = nil
        trial.shutterDate = nil
        if trial.stable {
            watchTorch(device, trial: trial, requestID: request.uniqueID)
            let labels = ["1 / 3  环境光采集中", "2 / 3  固定补光采集中", "3 / 3  再测环境光"]
            publish(labels[trial.frames.count])
        } else {
            publish(flash ? "1 / 2  闪光采集中" : "2 / 2  环境光采集中")
        }
        output.capturePhoto(with: request, delegate: self)
    }

    // Read from the session input on the callback thread rather than after
    // potentially expensive JPEG/DNG serialization on the camera queue.
    private static func torchState(_ output: AVCapturePhotoOutput) -> (active: Bool, level: Double)? {
        guard let input = output.connection(with: .video)?.inputPorts.first?.input as? AVCaptureDeviceInput else { return nil }
        return (input.device.isTorchActive, Double(input.device.torchLevel))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor settings: AVCaptureResolvedPhotoSettings) {
        let time = Date()
        let state = Self.torchState(output)
        queue.async {
            guard let trial = self.pair, trial.requestID == settings.uniqueID else { return }
            trial.shutterDate = time
            trial.torch?.shutterActive = state?.active
            trial.torch?.shutterLevel = state?.level
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didCapturePhotoFor settings: AVCaptureResolvedPhotoSettings) {
        let state = Self.torchState(output)
        queue.async {
            guard let trial = self.pair, trial.requestID == settings.uniqueID else { return }
            trial.torch?.endActive = state?.active
            trial.torch?.endLevel = state?.level
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        queue.async {
            guard let trial = self.pair, trial.requestID == photo.resolvedSettings.uniqueID else { return }
            if !photo.isRawPhoto {
                if error == nil { trial.pendingProcessed = photo.fileDataRepresentation() }
                return
            }
            if let error { self.finish(.failure(error)); return }
            guard let bytes = photo.fileDataRepresentation(), !bytes.isEmpty else {
                self.fail("相机未输出 RAW 原始文件，请重拍。")
                return
            }
            // Flash/exposure evidence can be present in the serialized DNG even when
            // the in-memory capture attachments expose only a subset of the EXIF.
            let noDecode = [kCGImageSourceShouldCache: false] as CFDictionary
            let source = CGImageSourceCreateWithData(bytes as CFData, noDecode)
            let fileMetadata = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, noDecode) as? [String: Any] } ?? [:]
            let key = kCGImagePropertyExifDictionary as String
            var exif = photo.metadata[key] as? [String: Any] ?? [:]
            exif.merge(fileMetadata[key] as? [String: Any] ?? [:]) { _, fileValue in fileValue }
            let rawFlash = exif[kCGImagePropertyExifFlash as String] as? NSNumber
            let wb = exif[kCGImagePropertyExifWhiteBalance as String] as? NSNumber
            let reportedISO = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first ??
                (exif[kCGImagePropertyExifISOSpeed as String] as? NSNumber)
            func positive(_ value: Any?) -> Double? {
                guard let n = (value as? NSNumber)?.doubleValue, n.isFinite, n > 0 else { return nil }
                return n
            }
            trial.pendingFrame = CameraFrame(
                data: bytes, exposureSeconds: positive(exif[kCGImagePropertyExifExposureTime as String]),
                iso: positive(reportedISO), aperture: positive(exif[kCGImagePropertyExifFNumber as String]),
                flashFired: rawFlash.map { ($0.intValue & 1) != 0 }, flashResolved: photo.resolvedSettings.isFlashEnabled,
                whiteBalance: wb.map { "EXIF-WB-\($0.intValue)" },
                capturedAt: trial.shutterDate ?? Date(),
                timestampSeconds: photo.timestamp.seconds.isFinite ? photo.timestamp.seconds : nil,
                requestedExposureSeconds: trial.requestedSeconds, requestedISO: trial.requestedISO,
                requestedFlash: trial.requestedFlash, focalLengthMM: positive(exif[kCGImagePropertyExifFocalLength as String]),
                orientation: ((fileMetadata[kCGImagePropertyOrientation as String] ??
                    photo.metadata[kCGImagePropertyOrientation as String]) as? NSNumber)?.intValue,
                lensModel: exif[kCGImagePropertyExifLensModel as String] as? String
            )
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async {
            guard let trial = self.pair, trial.requestID == settings.uniqueID else { return }
            trial.requestID = nil
            trial.torchObservers.removeAll()
            guard var frame = trial.pendingFrame else {
                self.fail(error?.localizedDescription ?? "未收到完整的 RAW 帧。")
                return
            }
            if let error { trial.warnings.append("相机返回附加提示：\(error.localizedDescription)") }
            frame.torch = trial.torch
            trial.frames.append((raw: frame, processed: trial.pendingProcessed))
            if trial.stable && trial.frames.count < 3 {
                self.prepareTorchFrame(trial)
            } else if !trial.stable && trial.frames.count == 1 {
                self.matchAmbientExposure(to: frame, in: trial)
            } else {
                self.completeSequence(trial)
            }
        }
    }

    private func completeSequence(_ trial: PairInProgress) {
        // Defer preview conversions until the last exposure, with the light off.
        let frames = trial.frames.map { item in
            var frame = item.raw
            frame.previewJPEG = Self.sRGBPreview(from: item.processed)
            return frame
        }
        if frames.contains(where: { $0.previewJPEG == nil }) {
            trial.warnings.append("部分处理后照片预览不可用，原始 DNG 已保留。")
        }
        let ambient = trial.stable ? frames[0] : frames[1]
        let lit = trial.stable ? frames[1] : frames[0]
        let after = trial.stable ? frames[2] : nil
        if let after {
            if frames.contains(where: { $0.torch?.isConsistent != true || $0.flashResolved || $0.flashFired == true }) {
                trial.warnings.append("拍摄期间的补光或闪光状态存疑，请在设备降温后重拍。")
            }
            trial.warnings += Self.warnings(ambient, after, checkFlash: false)
        }
        for warning in Self.warnings(ambient, lit, checkFlash: !trial.stable) where !trial.warnings.contains(warning) {
            trial.warnings.append(warning)
        }
        finish(.success(CameraPair(ambient: ambient, flash: lit, device: Self.modelCode,
            camera: "back-wide-1x", controls: trial.controls, warnings: trial.warnings, ambientAfter: after)))
    }

    private static func sRGBPreview(from data: Data?) -> Data? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: thumb.width, height: thumb.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.draw(thumb, in: CGRect(x: 0, y: 0, width: thumb.width, height: thumb.height))
        let bytes = NSMutableData()
        guard let image = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }

    private static func warnings(_ a: CameraFrame, _ f: CameraFrame, checkFlash: Bool) -> [String] {
        var warnings: [String] = []
        if checkFlash && (a.flashResolved || !f.flashResolved || a.flashFired == true || f.flashFired == false) {
            warnings.append("实际闪光记录与双拍要求不符，请重拍。")
        }
        if checkFlash && (a.flashFired == nil || f.flashFired == nil) {
            warnings.append("EXIF 闪光字段不完整，请核对系统回报的闪光状态。")
        }
        let checks: [(String, Double?, Double?)] = [
            ("曝光时间", a.exposureSeconds, f.exposureSeconds), ("ISO", a.iso, f.iso), ("光圈", a.aperture, f.aperture)
        ]
        for (name, left, right) in checks {
            guard let left, let right else { warnings.append("缺少实测\(name)，仅保留研究记录。"); continue }
            if abs(left - right) > 1e-6 * max(abs(left), abs(right)) {
                warnings.append("两帧\(name)不同，不能直接相减。")
            }
        }
        // EXIF values may be rounded. This is a metadata discrepancy hint, not a
        // validated accuracy tolerance; all original values remain in the bundle.
        for frame in [a, f] {
            let fields = [(frame.exposureSeconds, frame.requestedExposureSeconds), (frame.iso, frame.requestedISO)]
            if fields.contains(where: { actual, requested in
                guard let actual, let requested else { return false }
                return abs(actual - requested) > 0.02 * requested
            }) {
                warnings.append("实拍曝光或 ISO 与请求值相差超过 2%，请核对逐帧记录。")
                break
            }
        }
        if a.whiteBalance == nil || f.whiteBalance == nil {
            warnings.append("缺少逐帧白平衡记录。")
        } else if a.whiteBalance != f.whiteBalance {
            warnings.append("帧间 EXIF 白平衡模式不同，请核对 RAW 解码设置。")
        }
        return warnings
    }

    private func fail(_ message: String) { finish(.failure(CaptureIssue(message))) }

    private func finish(_ result: Result<CameraPair, Error>) {
        guard let trial = pair else { return }
        pair = nil
        trial.torchObservers.removeAll()
        if let device, (try? device.lockForConfiguration()) != nil {
            if trial.stable && device.isTorchModeSupported(.off) { device.torchMode = .off }
            if device.isFocusModeSupported(trial.oldFocus) { device.focusMode = trial.oldFocus }
            if device.isExposureModeSupported(trial.oldExposure) { device.exposureMode = trial.oldExposure }
            if device.isWhiteBalanceModeSupported(trial.oldWhiteBalance) { device.whiteBalanceMode = trial.oldWhiteBalance }
            device.unlockForConfiguration()
        } else if trial.stable && session.isRunning {
            // Dropping the capture session also releases the lamp if a device
            // interruption prevented reacquiring its configuration lock.
            session.stopRunning()
        }
        switch result {
        case .success(let capture):
            let message = trial.stable ? "三帧已采集" : "两帧已采集"
            publish(capture.warnings.isEmpty ? message : message + "，请查看质量提示")
        case .failure(let error): publish(error.localizedDescription)
        }
        DispatchQueue.main.async { trial.completion(result) }
    }

    private static var modelCode: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}
