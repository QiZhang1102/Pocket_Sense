import Foundation

@main
struct BundleSmoke {
    static func main() throws {
        let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let captures = work.appendingPathComponent("private", isDirectory: true)
        let reference = ObjectColorReading(red: 126, green: 77, blue: 51, method: "flash_difference", note: "fixture")
        let secondPick = ObjectColorReading(red: 120, green: 87, blue: 30, method: "flash_difference", note: "fixture")
        let single = ObjectColorReading(red: 70, green: 50, blue: 135, method: "flash_photo", note: "single-frame fallback")
        let demo = try CaptureBundleStore.saveDemo(warmLight: true, reading: reference, targetName: "Box / orange",
                                                   lighting: "Warm", rootDirectory: captures)
        try export(demo, to: work.appendingPathComponent("demo.zip"))

        // These intentionally tiny sentinel files exercise storage; never try to
        // decode them as photographs. This models the first release's metadata.
        let a = FrameEvidence(exposureS: 0.01, iso: 100, flash: false, exifFlashFired: false,
                              avResolvedFlashEnabled: false, requestedFlash: false, capturedAt: Date())
        let b = FrameEvidence(exposureS: 0.31, iso: 100, flash: true, exifFlashFired: true,
                              avResolvedFlashEnabled: true, requestedFlash: true, capturedAt: Date())
        let old = try CaptureBundleStore.saveRAW(ambient: Data([1, 2]), flash: Data([3, 4]), device: "iPhone fixture",
            camera: "wide", ambientEvidence: a, flashEvidence: b, controls: [], warnings: ["31× exposure mismatch"],
            rootDirectory: captures)
        let pairURL = old.directory.appendingPathComponent("pair.json")
        let originalMetadata = try Data(contentsOf: pairURL)
        let oldPair = try CaptureBundleStore.loadPair(old)
        precondition(oldPair.ambient.previewJPEG == nil && oldPair.flash.previewJPEG == nil)
        precondition(oldPair.ambient.exposureSeconds == 0.01 && oldPair.flash.exposureSeconds == 0.31)
        precondition(oldPair.ambient.data == Data([1, 2]) && oldPair.flash.data == Data([3, 4]))
        precondition(old.latestMeasurement == nil && old.exportNames.count == 3)
        // Appending through the same stale snapshot twice must retain both picks.
        _ = try CaptureBundleStore.attach(single, to: old, pointX: 0.2, pointY: 0.3,
                                          targetName: "old case", lighting: "ceiling")
        _ = try CaptureBundleStore.attach(single, to: old, pointX: 0.1, pointY: 0.8,
                                          targetName: "old case / edge")
        try export(old, to: work.appendingPathComponent("sentinel.zip"))
        let afterMetadata = try Data(contentsOf: pairURL)
        precondition(originalMetadata == afterMetadata)

        var companionA = oldPair.ambient
        companionA.previewJPEG = Data([10, 11])
        var companionB = oldPair.flash
        companionB.previewJPEG = Data([12, 13])
        let simulated = CameraPair(ambient: companionA, flash: companionB, device: oldPair.device,
                                   camera: oldPair.camera, controls: [], warnings: oldPair.warnings)
        // Test data represent independent persisted captures; no physical accuracy
        // assertion is made by this storage and comparison test.
        let prior = try CaptureBundleStore.save(simulated, reading: reference,
            targetName: "  Box / orange  ", lighting: "Daylight", rootDirectory: captures)
        _ = try CaptureBundleStore.attach(single, to: prior, pointX: 0.5, pointY: 0.5, targetName: "Box / orange")
        let current = try CaptureBundleStore.save(simulated, reading: secondPick,
            targetName: "box / ORANGE", lighting: "Warm", rootDirectory: captures)
        let diskPair = try CaptureBundleStore.loadPair(current)
        precondition(diskPair.ambient.previewJPEG == Data([10, 11]) && diskPair.flash.previewJPEG == Data([12, 13]))
        try export(current, to: work.appendingPathComponent("companion.zip"))

        let entries = try CaptureBundleStore.list(rootDirectory: captures)
        precondition(entries.count == 4)
        precondition(entries.first(where: { $0.id == old.id })?.measurements.count == 2)
        precondition(entries.first(where: { $0.id == current.id })?.latestMeasurement?.reading == secondPick)
        precondition(entries.first(where: { $0.id == demo.id })?.demoWarmLight == true)
        let delta = CaptureHistory.comparisons(for: current.latestMeasurement!, in: current, records: entries)
        precondition(delta.count == 1 && delta[0].previousCapture.id == prior.id)
        precondition(delta[0].redDelta == -6 && delta[0].greenDelta == 10 && delta[0].blueDelta == -21)
        precondition(delta[0].maxDelta == 21 && delta[0].measurement.lighting == "Daylight")
        let fallback = try CaptureBundleStore.attach(single, to: current, pointX: 0, pointY: 1, targetName: "Box / orange")
        precondition(CaptureHistory.comparisons(for: fallback.latestMeasurement!, in: current, records: entries).isEmpty)

        do {
            _ = try CaptureBundleStore.attach(reference, to: old, pointX: .nan, pointY: 0.5)
            fatalError("Invalid coordinates must fail")
        } catch CaptureStorageError.invalidSample { }
        do {
            _ = try CaptureBundleStore.saveRAW(ambient: Data(), flash: Data([1]), device: "", camera: "",
                ambientEvidence: a, flashEvidence: b, controls: [], warnings: [], rootDirectory: captures)
            fatalError("An empty frame must fail")
        } catch CaptureStorageError.invalidFrame { }

        try checkTorchTriplets(work: work, directory: captures, legacy: current)

        for capture in [old, prior, current] { try CaptureBundleStore.remove(capture, rootDirectory: captures) }
        let remaining = try CaptureBundleStore.list(rootDirectory: captures)
        precondition(remaining.count == 1 && remaining[0].isDemo)
        print("Verified legacy RAW re-analysis inputs, companion originals, append, reload, independent capture comparisons and deletion.")
    }

    static func checkTorchTriplets(work: URL, directory: URL, legacy: SavedCapture) throws {
        let sample = ObjectColorReading(red: 126, green: 77, blue: 51, method: "torch_difference", note: "storage test",
                                        torchDiagnostics: TorchDiagnostics(afterWeight: 0.5))
        let target = "Box / orange"
        let demo = try CaptureBundleStore.saveDemo(warmLight: true, stable: true, reading: sample,
                                                   targetName: target, rootDirectory: directory)
        try export(demo, to: work.appendingPathComponent("torch-demo.zip"))

        // Unique sentinel bytes verify order and rehydration; no DNG decoding.
        func frame(_ phase: UInt8) -> CameraFrame {
            let lit = phase == 1
            let level = lit ? TorchEvidence.fixedLevel : 0
            let torch = TorchEvidence(requestedLevel: level, startActive: lit, startLevel: level,
                                      shutterActive: lit, shutterLevel: level, endActive: lit, endLevel: level)
            return CameraFrame(data: Data([phase]), exposureSeconds: 0.01, iso: 100, aperture: 2,
                               flashFired: false, flashResolved: false, whiteBalance: nil, capturedAt: Date(),
                               timestampSeconds: Double(phase), requestedExposureSeconds: 0.01, requestedISO: 100,
                               requestedFlash: false, focalLengthMM: nil, orientation: nil, lensModel: nil,
                               previewJPEG: Data([64 + phase]), torch: torch)
        }
        let triplet = CameraPair(ambient: frame(0), flash: frame(1), device: legacy.device, camera: legacy.camera,
                                 controls: [], warnings: [], ambientAfter: frame(2))
        let first = try CaptureBundleStore.save(triplet, reading: sample, targetName: target, rootDirectory: directory)
        let reloaded = try CaptureBundleStore.loadPair(first)
        precondition(reloaded.isStable && reloaded.ambientAfter?.timestampSeconds == 2)
        precondition(reloaded.flash.torch == triplet.flash.torch && reloaded.flash.flashFired == false)
        precondition(reloaded.ambientAfter?.data == Data([2]) && reloaded.ambientAfter?.previewJPEG == Data([66]))
        _ = try CaptureBundleStore.attach(sample, to: first, pointX: 0.3, pointY: 0.6, targetName: target)
        try export(first, to: work.appendingPathComponent("torch-sentinel.zip"))
        let second = try CaptureBundleStore.save(triplet, reading: sample, targetName: target, rootDirectory: directory)
        let records = try CaptureBundleStore.list(rootDirectory: directory)
        precondition(records.filter(\.isStable).count == 3)
        let matches = CaptureHistory.comparisons(for: second.latestMeasurement!, in: second, records: records)
        precondition(matches.count == 1 && matches[0].previousCapture.id == first.id)
        precondition(matches[0].maxDelta == 0 && matches[0].measurement.pointX == 0.3)
        do {
            _ = try CaptureBundleStore.attach(sample, to: legacy, pointX: 0.3, pointY: 0.6)
            fatalError("Torch readings must never be attached to a flash pair")
        } catch CaptureStorageError.invalidSample { }
        var incomplete = triplet
        incomplete.ambientAfter = nil
        do {
            _ = try CaptureBundleStore.save(incomplete, rootDirectory: directory)
            fatalError("A partial torch capture must not become a legacy flash pair")
        } catch CaptureStorageError.unexpectedEntry { }
        for record in [demo, first, second] { try CaptureBundleStore.remove(record, rootDirectory: directory) }
    }

    static func export(_ capture: SavedCapture, to url: URL) throws {
        let temporary = try CaptureBundleStore.archive(capture)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.copyItem(at: temporary, to: url)
    }
}
