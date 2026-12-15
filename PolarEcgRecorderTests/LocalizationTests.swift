import XCTest
import PDFKit
@testable import PolarEcgRecorder

@MainActor
final class LocalizationTests: XCTestCase {
    func testLicenseNoticesAreBundled() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let notices = try String(contentsOf: url, encoding: .utf8)
        for component in ["Polar Electro Oy", "SwiftProtobuf", "Roy Marmelstein", "MiniZip", "Info-ZIP"] {
            XCTAssertTrue(notices.contains(component), component)
        }
    }

    func testBothLanguagesAndWidgetBundleContainTranslations() throws {
        let resources: [(String, String, String)] = [
            ("Mark Event", "Mark Event", "Označiť udalosť"),
            ("Update delayed · open app", "Update delayed · open app", "Oneskorená aktualizácia · otvorte aplikáciu")
        ]
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widgetURL = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil).first { $0.pathExtension == "appex" })
        let widget = try XCTUnwrap(Bundle(url: widgetURL))
        for key in ["CFBundleVersion", "CFBundleShortVersionString"] {
            let appValue = try XCTUnwrap(Bundle.main.infoDictionary?[key] as? String)
            XCTAssertEqual(widget.infoDictionary?[key] as? String, appValue)
        }
        for bundle in [Bundle.main, widget] {
            for (language, column) in [("en", 1), ("sk", 2)] {
                let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"))
                let localized = try XCTUnwrap(Bundle(path: path))
                if bundle == Bundle.main {
                    XCTAssertEqual(localized.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"), "ECG Event Recorder")
                }
                for (key, english, slovak) in resources {
                    XCTAssertEqual(localized.localizedString(forKey: key, value: nil, table: "Localizable"), column == 1 ? english : slovak)
                }
            }
        }
        let path = try XCTUnwrap(Bundle.main.path(forResource: "sk", ofType: "lproj"))
        let slovak = try XCTUnwrap(Bundle(path: path))
        XCTAssertTrue(slovak.localizedString(forKey: "NSBluetoothAlwaysUsageDescription", value: nil, table: "InfoPlist").contains("pripojenie k pásu"))
    }

    func testPDFUsesInAppLanguageOverride() async throws {
        let previous = UserDefaults.standard.object(forKey: AppLocalization.preferenceKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: AppLocalization.preferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: AppLocalization.preferenceKey) }
        }
        let override = Bundle.main.preferredLocalizations.first == "sk" ? "en" : "sk"
        UserDefaults.standard.set(override, forKey: AppLocalization.preferenceKey)
        XCTAssertEqual(AppLocalization.current.languageCode, override)
        try await testRuntimeLabelsAndPDFUseTheSelectedLanguage()
    }

    /// Run in en_US and sk_SK. Exercises runtime interpolation, PDF glyphs and
    /// decimal formatting while checking that machine-readable CSV stays stable.
    func testRuntimeLabelsAndPDFUseTheSelectedLanguage() async throws {
        let slovak = AppLocalization.current.languageCode == "sk"
        XCTAssertEqual(AppLocalization.current.text("Event \(3)"), slovak ? "Udalosť 3" : "Event 3")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        XCTAssertTrue(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        let batch: [(UInt64, Int32, Bool)] = (0..<12_350).map { index in
            let timestamp: UInt64 = start + UInt64(index * 1000 / 130)
            let voltage: Int32 = index % 130 == 30 ? 800 : 20
            return (timestamp, voltage, false)
        }
        storage.appendECGBatch(batch)
        storage.appendHeartRate(.init(timestamp: start, bpm: 75, rrIntervals: [800, 810], rmssd: 10.25))
        XCTAssertTrue(storage.markEvent(timestamp: start + 30_123))
        storage.stopSession()
        let group = try XCTUnwrap(storage.getGroupedSessions().first)
        let csv = try String(contentsOf: XCTUnwrap(group.hrvURL), encoding: .utf8)
        XCTAssertTrue(csv.contains("10.25"))
        XCTAssertTrue(csv.hasPrefix("timestamp,rmssd,rr_intervals_ms,sensor_contact\n"))
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let request = ReportRequest(catalog: catalog, selection: catalog.selection(group: group))
        let url = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains(slovak ? "SPRÁVA O ZÁZNAME EKG" : "ECG RECORDING REPORT"))
        XCTAssertTrue(text.contains(slovak ? "OZNAČENÁ UDALOSŤ 1 / 1" : "MANUAL EVENT 1 / 1"))
        XCTAssertTrue(text.contains(".123"))
        let numbers = NumberFormatter()
        numbers.locale = .current
        numbers.minimumFractionDigits = 2; numbers.maximumFractionDigits = 2
        let expectedScale = try XCTUnwrap(numbers.string(from: 1)) + " mV"
        XCTAssertTrue(text.contains(expectedScale))
        let attachment = XCTAttachment(data: try Data(contentsOf: url), uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = slovak ? "Slovak ECG report" : "English ECG report"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
