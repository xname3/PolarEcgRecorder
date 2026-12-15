import Foundation

/// A local, non-purgeable directory that stays writable while the device is locked
/// after the first unlock. Keep the exclusion on the directory and on replacements.
nonisolated enum PrivateFiles {
    static let root = URL.applicationSupportDirectory.appending(path: "ECG", directoryHint: .isDirectory)

    static func prepareDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try protect(directory)
    }

    static func protect(_ url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
        var location = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
    }

    static func prepareExistingFiles(at directory: URL = root) throws {
        try prepareDirectory(directory)
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) {
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { try protect(file) }
        }
    }

    static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

nonisolated struct StorageUsage {
    static let lowSpaceLimit: Int64 = 256 * 1024 * 1024
    let used: Int64
    let available: Int64?

    init(directory: URL = PrivateFiles.root) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        used = files.reduce(0) { $0 + PrivateFiles.size(of: $1) }
        available = PrivateFiles.availableBytes(at: directory)
    }
}

/// A recording can have several hourly parts. Apply retention to the whole
/// recording and use its newest written file to avoid deleting partial sessions.
nonisolated struct SavedRecording: Identifiable {
    let id: String
    let parts: [SessionGroup]
    var isEvent: Bool { parts.first?.isEventClip == true }
    var files: [URL] { parts.flatMap(\.allURLs) }
    var bytes: Int64 { files.reduce(0) { $0 + PrivateFiles.size(of: $1) } }

    static func group(_ parts: [SessionGroup]) -> [SavedRecording] {
        Dictionary(grouping: parts, by: \.recordingRootKey).map { key, values in
            SavedRecording(id: key, parts: values.sorted { ($0.partNumber ?? 0) < ($1.partNumber ?? 0) })
        }.sorted { $0.id > $1.id }
    }

    func expired(days: Int, now: Date) -> Bool {
        guard [7, 14, 30, 90].contains(days), !isEvent, !parts.isEmpty,
              parts.allSatisfy({ $0.partNumber != nil }) else { return false }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return files.allSatisfy { file in
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return false }
            return date < cutoff
        }
    }
}
