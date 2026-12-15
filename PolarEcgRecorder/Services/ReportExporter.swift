import Foundation

nonisolated struct ReportDocument {
    let request: ReportRequest
    let summaries: [RecordingReportData]
    let sections: [ReportSection]
    let numbers: [UInt64: Int]

    init(_ request: ReportRequest) throws {
        self.request = request
        let events = ReportSection.events(selection: request.selection, catalog: request.catalog)
        let selected = Set(request.selection.marks)
        guard Set(events.flatMap(\.marks)) == selected else { throw DataIntegrityError.noData }
        numbers = Dictionary(uniqueKeysWithValues: selected.sorted().enumerated().map { ($1, $0 + 1) })
        summaries = try request.selection.roots.sorted().map { try RecordingReportData(root: $0, request: request) }
        var result = events
        for summary in summaries {
            let grouped = Dictionary(grouping: summary.excerpts, by: \.range)
            for range in grouped.keys.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                let marks = selected.filter(range.contains).sorted()
                result.append(ReportSection(range: range, marks: marks, roots: [summary.root], excerpts: grouped[range] ?? []))
            }
        }
        if let measure = request.measurement {
            guard let root = request.measurementRoot, measure.duration <= 60_000,
                  request.selection.roots.contains(root) || events.contains(where: { $0.roots.contains(root) && measure.contained(in: $0.range) })
            else { throw DataIntegrityError.noData }
            if let index = result.firstIndex(where: { $0.roots.contains(root) && measure.contained(in: $0.range) }) {
                result[index].measurement = measure
            } else {
                // Clamp the extra context to the selected recording. Padding
                // past its boundaries would look like missing ECG in the PDF.
                guard let extent = summaries.first(where: { $0.root == root })?.extent,
                      measure.contained(in: extent) else { throw DataIntegrityError.noData }
                let start = measure.a.time - min(measure.a.time - extent.lowerBound, 2000)
                let end = measure.b.time + min(extent.upperBound - measure.b.time, 2001)
                result.append(ReportSection(range: start..<end, marks: selected.filter((start..<end).contains).sorted(),
                                            roots: [root], measurement: measure))
            }
        }
        guard !result.isEmpty || summaries.contains(where: { $0.extent != nil }) else {
            throw DataIntegrityError.noData
        }
        sections = result
    }
}

nonisolated enum ReportExporter {
    struct Package: Sendable {
        let url: URL
        let omitted: [String]
    }

    @concurrent static func create(_ request: ReportRequest) async throws -> URL {
        let package = try await prepare(request)
        guard package.omitted.isEmpty else {
            try? FileManager.default.removeItem(at: package.url.deletingLastPathComponent())
            throw IncompleteExport(details: package.omitted)
        }
        return package.url
    }

    private struct IncompleteExport: LocalizedError {
        let details: [String]
        var errorDescription: String? { details.joined(separator: "\n") }
    }

    /// Staging files never enter the recording directory. The caller owns the
    /// returned URL's temporary parent directory until the share sheet closes.
    @concurrent static func prepare(_ request: ReportRequest) async throws -> Package {
        try Task.checkCancellation()
        let document = try ReportDocument(request)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }
        try PrivateFiles.prepareDirectory(folder)
        let starts = document.sections.map(\.range.lowerBound) + document.summaries.compactMap { $0.extent?.lowerBound }
        guard let first = starts.min() else { throw DataIntegrityError.noData }
        let variant = request.trace == .original ? "RAW" : (request.trace == .both ? "RAW-Stabilized" : "Stabilized")
        let title = "ECG_Report_" + variant + "_" + ExportName.utc(first)
        let pdf = folder.appendingPathComponent(title + ".pdf")
        var omitted: [String] = []
        var attachments = [pdf]
        if request.requiresArchive && document.sections.isEmpty {
            // A valid summary can exist without a marked event or an eligible
            // one-minute excerpt. Never substitute unselected source files.
            var formats: [String] = []
            if request.analysis { formats.append("Analysis") }
            if request.csv { formats.append("CSV") }
            if request.edf { formats.append("EDF+") }
            if request.ishne { formats.append("ISHNE") }
            let reason = request.localization.text("The PDF contains a summary only. There are no ECG excerpts to attach. For complete CSV files, choose Export originals in Recordings.")
            omitted.append(formats.joined(separator: ", ") + " — " + reason)
        }
        try PDFReportGenerator.write(document: document, to: pdf) { index, signal, review in
            guard request.requiresArchive else { return }
            let section = document.sections[index]
            let name = ExportName.section(section, index: index)
            func output(_ suffix: String) -> URL {
                let url = folder.appendingPathComponent(name + suffix)
                attachments.append(url)
                return url
            }
            func write(_ value: String, _ suffix: String) throws {
                try Data(value.utf8).write(to: output(suffix), options: .withoutOverwriting)
            }
            // A format-specific limitation must not discard a valid report.
            // File I/O failures and cancellation still fail the entire operation.
            func optionalFile(_ suffix: String, _ generate: (URL) throws -> Void) throws {
                let url = folder.appendingPathComponent(name + suffix)
                do {
                    try generate(url)
                    attachments.append(url)
                } catch let error as EDFExporter.ExportError {
                    omitted.append(url.lastPathComponent + " — " + error.localizedDescription)
                } catch let error as ISHNEExporter.Failure {
                    omitted.append(url.lastPathComponent + " — " + error.localizedDescription)
                } catch let error as DataIntegrityError {
                    omitted.append(url.lastPathComponent + " — " + error.localizedDescription)
                }
            }
            try AnalysisExport.write(review: review, signal: signal, section: section, request: request, save: write)
            if request.edf {
                try optionalFile("_EDF-Plus.edf") { url in
                    try EDFExporter.write(samples: signal.ecg, events: section.marks, to: url,
                                          requestedRange: section.range)
                }
            }
            if request.ishne {
                try optionalFile("_ISHNE-130Hz.ecg") { url in
                    guard !signal.incomplete(in: section.range) else { throw ISHNEExporter.Failure.discontinuous }
                    try ISHNEExporter.write(samples: signal.ecg, to: url)
                }
            }

            // Do not copy the files or their EVENT flags. A neighbouring press
            // inside an overlapping time span may be outside the selection.
            var events = "timestamp_unix_ms,offset_from_section_ms\n"
            for mark in section.marks { events += "\(mark),\(mark - section.range.lowerBound)\n" }
            try write(events, "_Event-Marks.csv")
            if request.csv {
                var ecg = "timestamp_unix_ms,microvolts,flagged\n"
                for sample in signal.ecg {
                    ecg += "\(sample.timestamp),\(sample.microVolts),\(sample.isCorrupt ? 1 : 0)\n"
                }
                try write(ecg, "_ECG-RAW.csv")
                var hr = "timestamp_unix_ms,bpm,sensor_contact\n"
                for sample in signal.hr { hr += "\(sample.timestamp),\(sample.bpm),\(sample.contact.rawValue)\n" }
                try write(hr, "_HR-BPM.csv")
                var rr = "timestamp_unix_ms,rmssd_ms,rr_intervals_ms,sensor_contact\n"
                for sample in signal.rr {
                    let value = sample.rmssd.map { String($0) } ?? ""
                    let intervals = sample.rrIntervals.map(String.init).joined(separator: ";")
                    rr += "\(sample.timestamp),\(value),\(intervals),\(sample.contact.rawValue)\n"
                }
                try write(rr, "_HRV-RR.csv")
            } else {
                var times = "timestamp_unix_ms\n"
                for sample in signal.ecg { times += "\(sample.timestamp)\n" }
                try write(times, "_Sample-Times.csv")
            }
        }
        try Task.checkCancellation()
        var result = pdf
        if request.requiresArchive {
            if !omitted.isEmpty {
                let info = folder.appendingPathComponent("Omitted-files.txt")
                try Data(omitted.joined(separator: "\n").utf8).write(to: info, options: .withoutOverwriting)
                attachments.append(info)
            }
            result = folder.appendingPathComponent(title + ".zip")
            try ReportArchive.write(files: attachments, to: result)
            for file in attachments { try FileManager.default.removeItem(at: file) }
        }
        try PrivateFiles.protect(result)
        finished = true
        return Package(url: result, omitted: omitted)
    }
}
