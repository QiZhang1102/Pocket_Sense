import Foundation

extension CaptureBundleStore {
    static func save(_ pair: CameraPair, reading: ObjectColorReading? = nil,
                     pointX: Double = 0.5, pointY: Double = 0.5,
                     targetName: String = "", lighting: String = "", rootDirectory: URL? = nil) throws -> SavedCapture {
        let measurement = try reading.map {
            try StoredColorMeasurement(reading: $0, pointX: pointX, pointY: pointY,
                                       targetName: targetName, lighting: lighting)
        }
        let last = pair.ambientAfter.map { FrameAsset(data: $0.data, evidence: evidence($0), preview: $0.previewJPEG) }
        return try saveRAW(ambient: pair.ambient.data, flash: pair.flash.data, device: pair.device, camera: pair.camera,
                    ambientEvidence: evidence(pair.ambient), flashEvidence: evidence(pair.flash),
                    controls: pair.controls, warnings: pair.warnings, ambientPreview: pair.ambient.previewJPEG,
                    flashPreview: pair.flash.previewJPEG, ambientAfter: last, measurement: measurement, rootDirectory: rootDirectory)
    }

    static func loadPair(_ capture: SavedCapture) throws -> CameraPair {
        let (files, controls) = try storedFrames(capture)
        let frames = try files.map { try restoreFrame($0, in: capture) }
        return CameraPair(ambient: frames[0], flash: frames[1], device: capture.device, camera: capture.camera,
                          controls: controls, warnings: capture.warnings, ambientAfter: frames.count == 3 ? frames[2] : nil)
    }

    private static func restoreFrame(_ record: FrameRecord, in capture: SavedCapture) throws -> CameraFrame {
        let evidence = record.evidence
        // Version 0.1 wrote all three fields on every physical record. Never
        // substitute requested torch/flash status for a missing observation.
        guard let resolved = evidence.avResolvedFlashEnabled, let requested = evidence.requestedFlash,
              let date = evidence.capturedAt else { throw CaptureStorageError.unexpectedEntry }
        let data = try Data(contentsOf: capture.directory.appendingPathComponent(record.file),
                            options: .mappedIfSafe)
        guard !data.isEmpty else { throw CaptureStorageError.invalidFrame }
        let preview = try record.preview.map { name in
            try Data(contentsOf: capture.directory.appendingPathComponent(name), options: .mappedIfSafe)
        }
        return CameraFrame(data: data, exposureSeconds: evidence.exposureS, iso: evidence.iso, aperture: evidence.aperture,
                           flashFired: evidence.exifFlashFired, flashResolved: resolved, whiteBalance: evidence.whiteBalance,
                           capturedAt: date, timestampSeconds: evidence.mediaTimestampS,
                           requestedExposureSeconds: evidence.requestedExposureS, requestedISO: evidence.requestedIso,
                           requestedFlash: requested, focalLengthMM: evidence.focalLengthMm, orientation: evidence.exifOrientation,
                           lensModel: evidence.lensModel, previewJPEG: preview, torch: evidence.torch)
    }

    private static func evidence(_ frame: CameraFrame) -> FrameEvidence {
        // Preserve both sources, and withhold a combined reading on disagreement.
        let fired = frame.flashFired.flatMap { $0 == frame.flashResolved ? $0 : nil }
        return FrameEvidence(exposureS: frame.exposureSeconds, iso: frame.iso, aperture: frame.aperture,
            whiteBalance: frame.whiteBalance, flash: frame.torch == nil ? fired : nil, exifFlashFired: frame.flashFired,
            avResolvedFlashEnabled: frame.flashResolved, requestedFlash: frame.requestedFlash,
            requestedExposureS: frame.requestedExposureSeconds, requestedIso: frame.requestedISO,
            capturedAt: frame.capturedAt, mediaTimestampS: frame.timestampSeconds,
            focalLengthMm: frame.focalLengthMM, exifOrientation: frame.orientation, lensModel: frame.lensModel, torch: frame.torch)
    }
}
