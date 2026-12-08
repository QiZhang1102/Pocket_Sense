import Foundation

struct SavedCapture: Identifiable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    let isDemo: Bool
    let isStable: Bool
    let directory: URL
    let device: String
    let camera: String
    let warnings: [String]
    let measurements: [StoredColorMeasurement]
    let demoWarmLight: Bool?
    let previewNames: [String]
    let frameNames: [String]

    var latestMeasurement: StoredColorMeasurement? { measurements.last }
    var exportNames: [String] {
        [isStable ? "torch.json" : "pair.json"] + frameNames + previewNames
            + (measurements.isEmpty ? [] : ["color-readings.json"])
    }
}

/// This mirrors version 1 of the research CLI's pair sidecar. Missing measured
/// settings stay omitted; Apple's requested and resolved evidence stay separate.
struct FrameEvidence: Codable {
    var exposureS: Double?
    var iso: Double?
    var aperture: Double?
    var whiteBalance: String?
    var flash: Bool?
    var exifFlashFired: Bool?
    var avResolvedFlashEnabled: Bool?
    var requestedFlash: Bool?
    var requestedExposureS: Double?
    var requestedIso: Double?
    var capturedAt: Date?
    var mediaTimestampS: Double?
    var focalLengthMm: Double?
    var exifOrientation: Int?
    var lensModel: String?
    var torch: TorchEvidence?
    var simulatedTorchLevel: Double?
}

/// Keeping bytes separate from metadata avoids copying RAW payloads into JSON.
struct FrameAsset {
    let data: Data
    let evidence: FrameEvidence
    var preview: Data?
}

struct FrameRecord: Codable {
    let file: String
    let preview: String?
    let evidence: FrameEvidence
}

private struct CaptureMetadata: Codable {
    let schemaVersion: Int
    let captureId: UUID
    let createdAt: Date
    let sourceKind: String
    let scene: String
    let device: String
    let camera: String
    let inputDomain: String
    let acquisitionOs: String?
    let controls: [String]
    let warnings: [String]
    let ambientStable: Bool
    let geometryLocked: Bool
    let linearConfirmed: Bool
    let alignmentConfirmed: Bool
    let scaleReference: String
    let note: String
    var demoWarmLight: Bool?
    var demoFixtureVersion: Int?
    // V1 stays wire-compatible with the paired flash CLI and existing records.
    var ambientFile: String?
    var flashFile: String?
    var ambientPreview: String?
    var flashPreview: String?
    var ambient: FrameEvidence?
    var flash: FrameEvidence?

    // V2 has a different filename, version, acquisition label and frame layout.
    // The v1 CLI rejects this even if it is explicitly passed as --metadata.
    var acquisitionMode: String?
    var frames: [FrameRecord]?

    var isStable: Bool { schemaVersion == 2 }
    var sidecar: String { isStable ? "torch.json" : "pair.json" }

    var frameRecords: [FrameRecord] {
        if isStable { return frames ?? [] }
        guard let ambientFile, let flashFile, let ambient, let flash else { return [] }
        return [FrameRecord(file: ambientFile, preview: ambientPreview, evidence: ambient),
                FrameRecord(file: flashFile, preview: flashPreview, evidence: flash)]
    }

    static func roles(stable: Bool) -> [String] {
        stable ? ["ambient-before", "torch-on", "ambient-after"] : ["ambient", "flash"]
    }

    func validate() throws {
        let files = frameRecords
        let roles = Self.roles(stable: isStable)
        let suffix = sourceKind == "synthetic" ? ".npy" : ".dng"
        guard [1, 2].contains(schemaVersion), files.count == roles.count,
              !isStable || acquisitionMode == "torch_off_on_off" else {
            throw CaptureStorageError.unexpectedEntry
        }
        for (frame, role) in zip(files, roles) {
            guard frame.file == role + suffix,
                  frame.preview == nil || frame.preview == role + "-preview.jpg" else {
                throw CaptureStorageError.unexpectedEntry
            }
        }
    }

    func entry(in url: URL, readings: [StoredColorMeasurement]) -> SavedCapture {
        SavedCapture(id: captureId, createdAt: createdAt, isDemo: sourceKind == "synthetic",
                     isStable: isStable, directory: url, device: device, camera: camera, warnings: warnings,
                     measurements: readings, demoWarmLight: demoFixtureVersion == 1 ? demoWarmLight : nil,
                     previewNames: frameRecords.compactMap(\.preview), frameNames: frameRecords.map(\.file))
    }
}

/// Appending a measurement never rewrites the acquisition metadata or originals.
private struct MeasurementLog: Codable {
    var schemaVersion = 1
    let captureId: UUID
    var coordinateSpace = "Top-left origin, normalized [0,1] across the upright illuminated review image."
    var samplingRegion = "Square centered on the point; nominal side 4% of the shorter analysis image dimension, minimum radius 2 pixels, clipped at the boundary."
    var quantity = "Approximate 8-bit sRGB display estimate. Method and version accompany each reading; no validated accuracy or physical reflectance is implied."
    var measurements: [StoredColorMeasurement]
}

enum CaptureStorageError: LocalizedError {
    case invalidFrame, invalidSample, unexpectedEntry, archiveTooLarge, cannotCreateArchive

    var errorDescription: String? {
        switch self {
        case .invalidFrame: return "图像文件为空，请重新拍摄。"
        case .invalidSample: return "取样位置或颜色值无效，请重新选择。"
        case .unexpectedEntry: return "本地采集记录不完整，或目录与记录不一致。"
        case .archiveTooLarge: return "这组文件超出 ZIP 导出的大小限制。"
        case .cannotCreateArchive: return "无法创建导出文件，请检查可用空间。"
        }
    }
}

enum CaptureBundleStore {
    private static let measurementLock = NSLock()
    private static let readingFile = "color-readings.json"
    static func list(rootDirectory: URL? = nil) throws -> [SavedCapture] {
        let dir = try root(rootDirectory)
        let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
        return try items.compactMap { url -> SavedCapture? in
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            let metadata = try readMetadata(in: url, id: id)
            return metadata.entry(in: url, readings: try readMeasurements(in: url, id: id))
        }.sorted { $0.createdAt > $1.createdAt }
    }

    static func saveDemo(warmLight: Bool = false, stable: Bool = false, reading: ObjectColorReading? = nil,
                         pointX: Double = 0.5, pointY: Double = 0.5, targetName: String = "", lighting: String = "",
                         rootDirectory: URL? = nil) throws -> SavedCapture {
        let frames = CaptureMetadata.roles(stable: stable).indices.map { phase -> FrameAsset in
            // Model parameters, never device or shutter observations.
            let lit = phase == 1
            let settings = FrameEvidence(exposureS: 0.01, iso: 100, aperture: 2, whiteBalance: "raw_not_applied",
                                         flash: stable ? nil : lit, mediaTimestampS: stable ? Double(phase) : nil,
                                         simulatedTorchLevel: stable ? (lit ? TorchEvidence.fixedLevel : 0) : nil)
            let values = stable ? ObjectColorFixture.torchPixels(phase: phase, warmLight: warmLight)
                                : ObjectColorFixture.pixels(flash: lit, warmLight: warmLight)
            return FrameAsset(data: demoArray(values), evidence: settings)
        }
        let measurement = try reading.map {
            try StoredColorMeasurement(reading: $0, pointX: pointX, pointY: pointY, targetName: targetName, lighting: lighting)
        }
        return try saveFrames(frames, stable: stable, demoWarmLight: warmLight,
                              device: "PocketSense synthetic fixture", camera: "mathematical RGB array",
                              controls: [], warnings: ["演示数组按数学公式生成。"], measurement: measurement,
                              rootDirectory: rootDirectory)
    }

    static func saveRAW(ambient: Data, flash: Data, device: String, camera: String,
                        ambientEvidence: FrameEvidence, flashEvidence: FrameEvidence, controls: [String], warnings: [String],
                        ambientPreview: Data? = nil, flashPreview: Data? = nil, ambientAfter: FrameAsset? = nil,
                        measurement: StoredColorMeasurement? = nil, rootDirectory: URL? = nil) throws -> SavedCapture {
        var frames = [FrameAsset(data: ambient, evidence: ambientEvidence, preview: ambientPreview),
                      FrameAsset(data: flash, evidence: flashEvidence, preview: flashPreview)]
        if let ambientAfter { frames.append(ambientAfter) }
        return try saveFrames(frames, stable: ambientAfter != nil, demoWarmLight: nil, device: device, camera: camera,
                              controls: controls, warnings: warnings, measurement: measurement, rootDirectory: rootDirectory)
    }

    /// Appends safely when two views save against the same older record.
    static func attach(_ reading: ObjectColorReading, to record: SavedCapture, pointX: Double, pointY: Double,
                       targetName: String = "", lighting: String = "") throws -> SavedCapture {
        let measurement = try StoredColorMeasurement(reading: reading, pointX: pointX, pointY: pointY,
                                                     targetName: targetName, lighting: lighting)
        measurementLock.lock()
        defer { measurementLock.unlock() }
        let metadata = try readMetadata(in: record.directory, id: record.id)
        try checkMethod(reading, stable: metadata.isStable)
        var readings = try readMeasurements(in: record.directory, id: record.id)
        readings.append(measurement)
        try writeMeasurements(readings, in: record.directory, id: record.id)
        return metadata.entry(in: record.directory, readings: readings)
    }

    static func storedFrames(_ capture: SavedCapture) throws -> (files: [FrameRecord], controls: [String]) {
        let metadata = try readMetadata(in: capture.directory, id: capture.id)
        guard metadata.sourceKind == "unverified_capture" else { throw CaptureStorageError.unexpectedEntry }
        return (metadata.frameRecords, metadata.controls)
    }

    static func archive(_ capture: SavedCapture) throws -> URL {
        let source = capture.isDemo ? "Demo" : "RAW"
        let prefix = capture.isStable ? "PocketSense-Torch-\(source)" : "PocketSense-\(source)"
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("PocketSenseExports", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let name = "\(prefix)-\(capture.id.uuidString.prefix(8))-\(UUID().uuidString.prefix(8)).zip"
        let url = temp.appendingPathComponent(name)
        do {
            let metadata = try readMetadata(in: capture.directory, id: capture.id)
            let readings = try readMeasurements(in: capture.directory, id: capture.id)
            let names = metadata.entry(in: capture.directory, readings: readings).exportNames
            try CaptureArchive.write(directory: capture.directory, names: names, to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func remove(_ capture: SavedCapture, rootDirectory: URL? = nil) throws {
        let expected = try root(rootDirectory).appendingPathComponent(capture.id.uuidString, isDirectory: true)
        guard capture.directory.standardizedFileURL.path == expected.standardizedFileURL.path else {
            throw CaptureStorageError.unexpectedEntry
        }
        measurementLock.lock()
        defer { measurementLock.unlock() }
        try FileManager.default.removeItem(at: expected)
    }

    private static func root(_ override: URL?) throws -> URL {
        var directory: URL
        if let override {
            directory = override
        } else {
            directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
                .appendingPathComponent("PocketSenseCaptures", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }

    private static func checkMethod(_ reading: ObjectColorReading, stable: Bool) throws {
        let torch = reading.isStable || reading.method == "torch_photo"
        guard torch == stable else { throw CaptureStorageError.invalidSample }
    }

    private static func saveFrames(_ assets: [FrameAsset], stable: Bool, demoWarmLight: Bool?,
                                   device: String, camera: String, controls: [String], warnings: [String],
                                   measurement: StoredColorMeasurement?, rootDirectory: URL?) throws -> SavedCapture {
        let demo = demoWarmLight != nil
        let roles = CaptureMetadata.roles(stable: stable)
        guard assets.count == roles.count, assets.allSatisfy({ !$0.data.isEmpty }) else {
            throw CaptureStorageError.invalidFrame
        }
        guard stable || assets.allSatisfy({ $0.evidence.torch == nil }) else {
            throw CaptureStorageError.unexpectedEntry
        }
        if let measurement { try checkMethod(measurement.reading, stable: stable) }
        let files = zip(roles, assets).map { role, asset in
            FrameRecord(file: role + (demo ? ".npy" : ".dng"),
                        preview: asset.preview == nil ? nil : role + "-preview.jpg",
                        evidence: asset.evidence)
        }
        var metadata = CaptureMetadata(schemaVersion: stable ? 2 : 1, captureId: UUID(), createdAt: Date(),
            sourceKind: demo ? "synthetic" : "unverified_capture", scene: "unknown", device: device, camera: camera,
            inputDomain: demo ? "linear_srgb" : "linear_camera_rgb",
            acquisitionOs: demo ? nil : ProcessInfo.processInfo.operatingSystemVersionString,
            controls: controls, warnings: warnings, ambientStable: false, geometryLocked: false,
            linearConfirmed: demo, alignmentConfirmed: demo, scaleReference: "unknown",
            note: demo ? "Synthetic co-registered linear arrays for checking the file pipeline."
                       : "Preserved Bayer RAW originals. Inspect all frames and acquisition conditions before quantitative use.",
            demoWarmLight: demoWarmLight, demoFixtureVersion: demo ? 1 : nil)
        if stable {
            metadata.acquisitionMode = "torch_off_on_off"
            metadata.frames = files
        } else {
            metadata.ambientFile = files[0].file
            metadata.ambientPreview = files[0].preview
            metadata.ambient = files[0].evidence
            metadata.flashFile = files[1].file
            metadata.flashPreview = files[1].preview
            metadata.flash = files[1].evidence
        }
        let directory = try root(rootDirectory)
        let name = metadata.captureId.uuidString
        let staging = directory.appendingPathComponent(".staging-\(name)", isDirectory: true)
        let final = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }

        for (file, asset) in zip(files, assets) {
            try asset.data.write(to: staging.appendingPathComponent(file.file))
            if let preview = asset.preview, let name = file.preview {
                try preview.write(to: staging.appendingPathComponent(name))
            }
        }
        let readings = measurement.map { [$0] } ?? []
        if !readings.isEmpty { try writeMeasurements(readings, in: staging, id: metadata.captureId) }
        try encoder().encode(metadata).write(to: staging.appendingPathComponent(metadata.sidecar))
        try FileManager.default.moveItem(at: staging, to: final)
        return metadata.entry(in: final, readings: readings)
    }

    private static func readMetadata(in directory: URL, id: UUID) throws -> CaptureMetadata {
        let torch = directory.appendingPathComponent("torch.json")
        let url = FileManager.default.fileExists(atPath: torch.path) ? torch : directory.appendingPathComponent("pair.json")
        let metadata = try decoder().decode(CaptureMetadata.self, from: Data(contentsOf: url))
        guard id == metadata.captureId, UUID(uuidString: directory.lastPathComponent) == id,
              url.lastPathComponent == metadata.sidecar else { throw CaptureStorageError.unexpectedEntry }
        try metadata.validate()
        return metadata
    }

    private static func readMeasurements(in directory: URL, id: UUID) throws -> [StoredColorMeasurement] {
        let url = directory.appendingPathComponent(readingFile)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let log = try decoder().decode(MeasurementLog.self, from: Data(contentsOf: url))
        guard log.schemaVersion == 1, log.captureId == id else { throw CaptureStorageError.unexpectedEntry }
        return log.measurements
    }

    private static func writeMeasurements(_ readings: [StoredColorMeasurement], in directory: URL, id: UUID) throws {
        let log = MeasurementLog(captureId: id, measurements: readings)
        try encoder().encode(log).write(to: directory.appendingPathComponent(readingFile), options: .atomic)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)
        }
        return decoder
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { value, encoder in
            var field = encoder.singleValueContainer()
            try field.encode(value.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func demoArray(_ values: [Float]) -> Data {
        let shape = "{'descr': '<f4', 'fortran_order': False, 'shape': (\(ObjectColorFixture.height), \(ObjectColorFixture.width), 3), }"
        let padding = (64 - (10 + shape.utf8.count + 1) % 64) % 64
        let header = Data((shape + String(repeating: " ", count: padding) + "\n").utf8)
        var data = Data([0x93, 0x4e, 0x55, 0x4d, 0x50, 0x59, 1, 0])
        data.appendLittleEndian(UInt16(header.count))
        data.append(header)
        for value in values {
            data.appendLittleEndian(value.bitPattern)
        }
        return data
    }
}
