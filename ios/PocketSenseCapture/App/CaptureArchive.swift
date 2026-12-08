import Foundation
import zlib

extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var number = value.littleEndian
        Swift.withUnsafeBytes(of: &number) { append(contentsOf: $0) }
    }
}

/// Flat ZIP/STORE, streamed in 1 MiB chunks so a pair of large DNGs does not
/// need to be materialized a second time. DNGs already contain compressed data.
enum CaptureArchive {
    private static let fileFlags: UInt16 = 0x0008 // sizes and CRC follow data
    private static let date1980: UInt16 = 33      // January 1, 1980 (ZIP minimum)

    static func write(directory: URL, names: [String], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CaptureStorageError.cannotCreateArchive
        }
        let destination = try FileHandle(forWritingTo: url)
        defer { try? destination.close() }

        var central = Data()
        for name in names {
            let start = try limit(destination.offset())
            let filename = Data(name.utf8)
            let input = try FileHandle(forReadingFrom: directory.appendingPathComponent(name))
            defer { try? input.close() }
            var local = Data()
            local.appendLittleEndian(UInt32(0x04034b50))
            appendCommonHeader(to: &local, checksum: 0, size: 0, nameLength: UInt16(filename.count))
            local.append(filename)
            try destination.write(contentsOf: local)

            var size: UInt64 = 0
            var checksum: uLong = 0
            while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
                checksum = block.withUnsafeBytes {
                    crc32(checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt(block.count))
                }
                size += UInt64(block.count)
                try destination.write(contentsOf: block)
            }
            let size32 = try limit(size)
            var descriptor = Data()
            descriptor.appendLittleEndian(UInt32(0x08074b50))
            descriptor.appendLittleEndian(UInt32(checksum))
            descriptor.appendLittleEndian(size32)
            descriptor.appendLittleEndian(size32)
            try destination.write(contentsOf: descriptor)

            central.appendLittleEndian(UInt32(0x02014b50))
            central.appendLittleEndian(UInt16(20)) // version made by
            appendCommonHeader(to: &central, checksum: UInt32(checksum), size: size32, nameLength: UInt16(filename.count))
            central.appendLittleEndian(UInt16(0)) // comment length
            central.appendLittleEndian(UInt16(0)) // disk
            central.appendLittleEndian(UInt16(0)) // internal attributes
            central.appendLittleEndian(UInt32(0)) // external attributes
            central.appendLittleEndian(start)
            central.append(filename)
        }
        let centralStart = try limit(destination.offset())
        try destination.write(contentsOf: central)
        var end = Data()
        end.appendLittleEndian(UInt32(0x06054b50))
        end.appendLittleEndian(UInt16(0))
        end.appendLittleEndian(UInt16(0))
        end.appendLittleEndian(UInt16(names.count))
        end.appendLittleEndian(UInt16(names.count))
        end.appendLittleEndian(UInt32(central.count))
        end.appendLittleEndian(centralStart)
        end.appendLittleEndian(UInt16(0)) // no archive comment
        try destination.write(contentsOf: end)
        try destination.synchronize()
    }

    private static func appendCommonHeader(to header: inout Data, checksum: UInt32, size: UInt32, nameLength: UInt16) {
        header.appendLittleEndian(UInt16(20)) // version needed
        header.appendLittleEndian(fileFlags)
        header.appendLittleEndian(UInt16(0)) // uncompressed
        header.appendLittleEndian(UInt16(0)) // time
        header.appendLittleEndian(date1980)
        header.appendLittleEndian(checksum)
        header.appendLittleEndian(size)
        header.appendLittleEndian(size)
        header.appendLittleEndian(nameLength)
        header.appendLittleEndian(UInt16(0)) // extra fields
    }

    private static func limit(_ number: UInt64) throws -> UInt32 {
        guard number < UInt64(UInt32.max) else { throw CaptureStorageError.archiveTooLarge }
        return UInt32(number)
    }
}
