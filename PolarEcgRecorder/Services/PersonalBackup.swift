import Foundation
import CryptoKit

/// The archive is local and unencrypted. A checksum detects accidental damage,
/// it does not authenticate the sender. Only import backups you created yourself.
nonisolated enum PersonalBackup {
    private static let signature = Data("POLARECG1\n".utf8)
    private static let blockSize = 256 * 1024
    private static let maximumIndexSize = 16 * 1024 * 1024

    private struct Entry: Codable {
        let name: String
        let size: Int64
    }

    enum Problem: LocalizedError {
        case damaged, conflict, unavailable, empty
        var errorDescription: String? {
            let l = AppLocalization.current
            return switch self {
            case .damaged: l.text("Invalid or damaged backup. No files were restored.")
            case .conflict: l.text("A different local file has the same name. Restore cancelled to protect your data.")
            case .unavailable: l.text("Finish recording before restoring a backup.")
            case .empty: l.text("There are no saved records or profile details to back up.")
            }
        }
    }

    @concurrent static func prepareForSharing(directory: URL = PrivateFiles.root) async throws -> TemporaryShareFile {
        try Task.checkCancellation()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = TemporaryShareFile(url: folder.appendingPathComponent("PolarECG.ecgbackup"))
        try PrivateFiles.prepareDirectory(folder)
        try write(to: file.url, directory: directory)
        try Task.checkCancellation()
        return file
    }

    /// The length-prefixed index and each file are covered by one SHA-256 digest.
    /// Copy fixed-size blocks to avoid holding a day of ECG in memory.
    static func write(to url: URL, directory: URL = PrivateFiles.root) throws {
        let groups = StorageManager(directory: directory).getGroupedSessions()
        var files = groups.flatMap(\.allURLs)
        let marks = Set(groups.flatMap(ECGAnalyzer.eventTimestamps))
        let other = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        files += other.filter { file in
            let name = file.lastPathComponent
            return name == PersonalRecords.profileName || PersonalRecords.noteTimestamp(name).map(marks.contains) == true
        }
        guard !files.isEmpty else { throw Problem.empty }
        let entries = files.map { Entry(name: $0.lastPathComponent, size: PrivateFiles.size(of: $0)) }
        for (file, entry) in zip(files, entries) {
            try Task.checkCancellation()
            guard valid(entry) else { throw Problem.damaged }
            try validateContents(file)
        }
        let index = try JSONEncoder().encode(entries)
        guard index.count <= maximumIndexSize else { throw Problem.damaged }
        var header = signature
        var length = UInt32(index.count).bigEndian
        header.append(withUnsafeBytes(of: &length) { Data($0) })
        header.append(index)
        try header.write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: url) } }
        try PrivateFiles.protect(url)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try output.seekToEnd()
        var hash = SHA256()
        hash.update(data: header)
        for (file, entry) in zip(files, entries) {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            guard try input.seekToEnd() == UInt64(entry.size) else { throw Problem.damaged }
            try input.seek(toOffset: 0)
            try copy(bytes: entry.size, from: input, to: output, hash: &hash)
        }
        try output.write(contentsOf: Data(hash.finalize()))
        try output.synchronize()
        success = true
    }

    @discardableResult
    static func restore(from source: URL, directory: URL = PrivateFiles.root) throws -> Int {
        let fm = FileManager.default
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var hash = SHA256()
        let prefix = try read(signature.count + 4, from: input)
        guard prefix.starts(with: signature) else { throw Problem.damaged }
        let length = prefix.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= maximumIndexSize else { throw Problem.damaged }
        let index = try read(length, from: input)
        hash.update(data: prefix)
        hash.update(data: index)
        guard let entries = try? JSONDecoder().decode([Entry].self, from: index), !entries.isEmpty,
              Set(entries.map(\.name)).count == entries.count else { throw Problem.damaged }
        try PrivateFiles.prepareDirectory(directory)
        let staging = directory.appendingPathComponent(UUID().uuidString)
        try PrivateFiles.prepareDirectory(staging)
        defer { try? fm.removeItem(at: staging) }
        var pending: [(source: URL, destination: URL)] = []
        for entry in entries {
            guard valid(entry) else { throw Problem.damaged }
            let staged = staging.appendingPathComponent(entry.name)
            try Data().write(to: staged, options: .withoutOverwriting)
            try PrivateFiles.protect(staged)
            let output = try FileHandle(forWritingTo: staged)
            do {
                try copy(bytes: entry.size, from: input, to: output, hash: &hash)
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            pending.append((staged, directory.appendingPathComponent(entry.name)))
        }
        let checksum = try read(SHA256.byteCount, from: input)
        guard checksum == Data(hash.finalize()), (try input.read(upToCount: 1) ?? Data()).isEmpty else {
            throw Problem.damaged
        }
        for item in pending {
            try validateContents(item.source)
            if fm.fileExists(atPath: item.destination.path),
               !fm.contentsEqual(atPath: item.destination.path, andPath: item.source.path) {
                throw Problem.conflict
            }
        }
        var added: [URL] = []
        do {
            for item in pending where !fm.fileExists(atPath: item.destination.path) {
                try Task.checkCancellation()
                try fm.moveItem(at: item.source, to: item.destination)
                added.append(item.destination)
            }
        } catch {
            for url in added { try? fm.removeItem(at: url) }
            throw error
        }
        return added.count
    }

    private static func valid(_ entry: Entry) -> Bool {
        guard entry.size > 0, entry.name.utf8.count < 128 else { return false }
        if entry.name == PersonalRecords.profileName || PersonalRecords.noteTimestamp(entry.name) != nil {
            return entry.size <= maximumIndexSize
        }
        return entry.name.wholeMatch(of: /(?:ECG|HR|HRV|EVENT)_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(?:_event(?:_[0-9]+)?|(?:_[0-9]+)?_part[0-9]{4,})\.csv/) != nil
    }

    private static func validateContents(_ url: URL) throws {
        if url.pathExtension == "json" {
            let data = try Data(contentsOf: url)
            if url.lastPathComponent == PersonalRecords.profileName {
                _ = try JSONDecoder().decode(PersonalProfile.self, from: data)
            } else {
                _ = try JSONDecoder().decode(SymptomNote.self, from: data)
            }
            return
        }
        guard let prefix = url.lastPathComponent.split(separator: "_").first,
              let kind = RecordingCSV(rawValue: String(prefix)) else { throw Problem.damaged }
        let header = kind.header
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try read(header.utf8.count, from: file) == Data(header.utf8) else { throw Problem.damaged }
    }

    private static func read(_ count: Int, from file: FileHandle) throws -> Data {
        guard let data = try file.read(upToCount: count), data.count == count else { throw Problem.damaged }
        return data
    }

    private static func copy(bytes: Int64, from input: FileHandle, to output: FileHandle, hash: inout SHA256) throws {
        var remaining = bytes
        while remaining > 0 {
            try Task.checkCancellation()
            let data = try read(Int(min(Int64(blockSize), remaining)), from: input)
            try output.write(contentsOf: data)
            hash.update(data: data)
            remaining -= Int64(data.count)
        }
    }
}
