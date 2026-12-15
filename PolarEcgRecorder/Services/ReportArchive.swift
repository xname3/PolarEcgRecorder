import Foundation
import Compression
import zlib

extension Data {
    nonisolated mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}

/// A flat ZIP containing only the explicitly supplied files. Stream one attachment
/// at a time and fail closed rather than truncate a ZIP32 size or offset.
nonisolated enum ReportArchive {
    static func write(files: [URL], to url: URL) throws {
        guard !files.isEmpty, files.count < Int(UInt16.max) else { throw CocoaError(.fileWriteOutOfSpace) }
        try Data().write(to: url, options: .withoutOverwriting)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: url) } }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var directory = Data()
        var names = Set<String>()
        func offset() throws -> UInt32 {
            guard let value = UInt32(exactly: try output.offset()), value != .max else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            return value
        }

        for file in files {
            try Task.checkCancellation()
            let name = Data(file.lastPathComponent.utf8)
            guard !name.isEmpty, name.count <= Int(UInt16.max),
                  names.insert(file.lastPathComponent).inserted else { throw CocoaError(.fileWriteInvalidFileName) }
            let source = try Data(contentsOf: file, options: .mappedIfSafe)
            guard source.count < Int(UInt32.max) else { throw CocoaError(.fileWriteOutOfSpace) }
            let crc = source.withUnsafeBytes {
                crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(source.count))
            }
            let compressed = deflateIfSmaller(source)
            let payload = compressed ?? source
            let position = try offset()
            var header = Data()
            // version, UTF-8, method, time, 1980-01-01. Omit source file metadata.
            for field: UInt16 in [20, 0x0800, compressed == nil ? 0 : 8, 0, 0x0021] {
                header.appendLittleEndian(field)
            }
            header.appendLittleEndian(UInt32(crc))
            header.appendLittleEndian(UInt32(payload.count))
            header.appendLittleEndian(UInt32(source.count))
            header.appendLittleEndian(UInt16(name.count))
            header.appendLittleEndian(UInt16(0))

            var local = Data()
            local.appendLittleEndian(UInt32(0x04034b50))
            local.append(header)
            local.append(name)
            try output.write(contentsOf: local)
            try output.write(contentsOf: payload)

            directory.appendLittleEndian(UInt32(0x02014b50))
            directory.appendLittleEndian(UInt16(20))
            directory.append(header)
            directory.append(Data(repeating: 0, count: 10))
            directory.appendLittleEndian(position)
            directory.append(name)
        }
        let directoryStart = try offset()
        try output.write(contentsOf: directory)
        _ = try offset()
        var end = Data()
        end.appendLittleEndian(UInt32(0x06054b50))
        end.appendLittleEndian(UInt32(0))
        end.appendLittleEndian(UInt16(files.count))
        end.appendLittleEndian(UInt16(files.count))
        end.appendLittleEndian(UInt32(directory.count))
        end.appendLittleEndian(directoryStart)
        end.appendLittleEndian(UInt16(0))
        try output.write(contentsOf: end)
        try output.close()
        complete = true
    }

    private static func deflateIfSmaller(_ source: Data) -> Data? {
        guard !source.isEmpty else { return nil }
        var compressed = Data(count: source.count)
        let size = compressed.withUnsafeMutableBytes { destination in
            source.withUnsafeBytes { input -> Int in
                guard let src = input.bindMemory(to: UInt8.self).baseAddress,
                      let dst = destination.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dst, destination.count, src, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard size > 0, size < source.count else { return nil }
        compressed.count = size
        return compressed
    }
}
