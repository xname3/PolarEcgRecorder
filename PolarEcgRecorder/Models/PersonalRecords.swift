import Foundation

/// A civil date has no time zone. Only the picker and localized formatting
/// need an instant. Both use the same fixed zone for that conversion.
nonisolated struct BirthDate: Codable, Equatable, Sendable {
    private static let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
    let pickerDate: Date

    init(_ date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let localTime = date.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: date)))
        pickerDate = calendar.startOfDay(for: localTime)
    }

    func formatted(locale: Locale) -> String {
        pickerDate.formatted(Date.FormatStyle(locale: locale, calendar: Calendar(identifier: .gregorian),
                                              timeZone: .gmt).year().month().day())
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let day = try container.decode(String.self)
        guard let date = try? Self.format.parse(day), Self.format.format(date) == day else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid birth date")
        }
        self.init(date, timeZone: .gmt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Self.format.format(pickerDate))
    }
}

nonisolated struct PersonalProfile: Codable, Equatable, Sendable {
    var name = ""
    var birthDate: BirthDate?
    var sex = ""
    var medications = ""
    var conditions = ""
    var notes = ""

    func fields(_ l: AppLocalization) -> [String: String] {
        let date = birthDate?.formatted(locale: l.locale) ?? ""
        return [
            l.text("Name"): name, l.text("Date of birth"): date, l.text("Sex"): sex,
            l.text("Medications"): medications, l.text("Known conditions"): conditions, l.text("Notes"): notes
        ].filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

nonisolated enum Symptom: String, CaseIterable, Codable, Identifiable {
    case flutter, missed, pause, strongBeat, racing, dizziness, breathlessness, discomfort, other
    var id: String { rawValue }
    func label(_ l: AppLocalization) -> String {
        switch self {
        case .flutter: l.text("Fluttering")
        case .missed: l.text("Skipped beat sensation")
        case .pause: l.text("Pause")
        case .strongBeat: l.text("Forceful beat")
        case .racing: l.text("Racing heart")
        case .dizziness: l.text("Dizziness")
        case .breathlessness: l.text("Shortness of breath")
        case .discomfort: l.text("Chest discomfort")
        case .other: l.text("Other")
        }
    }
}

nonisolated enum BodyPosition: String, Codable, CaseIterable, Sendable {
    case lying, seated, standing, changing
    func label(_ l: AppLocalization) -> String {
        switch self {
        case .lying: l.text("Lying down")
        case .seated: l.text("Sitting")
        case .standing: l.text("Standing")
        case .changing: l.text("Changing position")
        }
    }
}

nonisolated enum EventActivity: String, Codable, CaseIterable, Sendable {
    case resting, walking, exercise, lifting, other
    func label(_ l: AppLocalization) -> String {
        switch self {
        case .resting: l.text("At rest")
        case .walking: l.text("Walking")
        case .exercise: l.text("Exercise")
        case .lifting: l.text("Lifting")
        case .other: l.text("Other")
        }
    }
}

nonisolated struct SymptomNote: Codable, Equatable, Sendable {
    var symptom: Symptom?
    var text = ""
    var position: BodyPosition?
    var activity: EventActivity?
    var intensity: Int?
    var secondsBeforePress: Int?
    var accompanying: Set<Symptom> = []

    func estimatedTime(for mark: UInt64) -> UInt64? {
        guard let secondsBeforePress, (0...Int(RecordingPolicy.preEventSeconds)).contains(secondsBeforePress) else { return nil }
        let offset = UInt64(secondsBeforePress * 1000)
        return offset <= mark ? mark - offset : nil
    }

    func description(_ l: AppLocalization) -> String {
        var items = [symptom?.label(l), position?.label(l), activity?.label(l)].compactMap { $0 }
        if let intensity { items.append(l.text("Intensity") + " \(intensity)/5") }
        if let secondsBeforePress { items.append(l.text("Estimated time before press") + " \(secondsBeforePress) s") }
        items += Symptom.allCases.filter { accompanying.contains($0) && $0 != symptom }.map { $0.label(l) }
        items.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return items.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Keep personal text out of preferences, URLs and machine-readable raw sensor files.
nonisolated struct PersonalRecords: Sendable {
    static let shared = PersonalRecords()
    static let profileName = "profile.json"
    let directory: URL

    init(directory: URL = PrivateFiles.root) { self.directory = directory }
    private func noteName(_ timestamp: UInt64) -> String { "note_\(timestamp).json" }

    private func read<T: Decodable>(_ name: String, default fallback: T) throws -> T {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return fallback }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func write<T: Encodable>(_ value: T?, name: String) throws {
        let url = directory.appendingPathComponent(name)
        guard let value else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try PrivateFiles.prepareDirectory(directory)
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try PrivateFiles.protect(url)
    }

    func profile() throws -> PersonalProfile { try read(Self.profileName, default: PersonalProfile()) }
    func save(_ profile: PersonalProfile) throws {
        try write(profile == PersonalProfile() ? nil : profile, name: Self.profileName)
    }
    func note(for timestamp: UInt64) throws -> SymptomNote {
        try read(noteName(timestamp), default: SymptomNote())
    }
    func save(_ note: SymptomNote, for timestamp: UInt64) throws {
        try write(note == SymptomNote() ? nil : note, name: noteName(timestamp))
    }

    static func noteTimestamp(_ name: String) -> UInt64? {
        guard name.hasPrefix("note_"), name.hasSuffix(".json") else { return nil }
        return UInt64(name.dropFirst(5).dropLast(5))
    }

    func notes() throws -> [UInt64: SymptomNote] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var notes: [UInt64: SymptomNote] = [:]
        for timestamp in names.compactMap(Self.noteTimestamp) {
            notes[timestamp] = try note(for: timestamp)
        }
        return notes
    }
}
