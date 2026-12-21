import Foundation

public struct Person: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    public let email: String
    public var id: String { email.lowercased() }

    public init(name: String, email: String) {
        self.name = name
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isAddress(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              parts[1].dropFirst().dropLast().contains(".") else { return false }
        return !parts.joined().contains { $0.isWhitespace || ",;<>".contains($0) }
    }
}

public struct Preset: Codable, Identifiable, Sendable {
    public let name: String
    public let people: [Person]
    public var id: String { Self.identifier(for: name) }

    public static func nameConflict(_ name: String, replacing id: String?, in presets: [Preset]) -> String? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = identifier(for: cleaned)
        guard candidate != id, presets.contains(where: { $0.id == candidate }) else { return nil }
        return "„\(cleaned)“ gibt es schon"
    }

    private static func identifier(for name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: nil)
    }

    public init(name: String, people: [Person]) throws {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.people = Preset.unique(people)
        guard !self.name.isEmpty, !people.isEmpty, people.allSatisfy({ Person.isAddress($0.email) }) else {
            throw MeetingError.message("Enter a preset name and at least one valid email address.")
        }
    }

    public static func unique(_ people: [Person]) -> [Person] {
        var seen = Set<String>()
        return people.filter { seen.insert($0.id).inserted }
    }

    public static func resolve(_ names: [String], in presets: [Preset]) throws -> [Person] {
        try unique(names.flatMap { name in
            guard let preset = presets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw MeetingError.message("Unknown invite preset “\(name)”.")
            }
            return preset.people
        })
    }
}

public enum InviteChip: Identifiable, Sendable {
    case person(Person)
    case preset(Preset)

    public enum ID: Hashable, Sendable {
        case person(String)
        case preset(String)
    }

    public var id: ID {
        switch self {
        case .person(let person): .person(person.id)
        case .preset(let preset): .preset(preset.id)
        }
    }

    fileprivate var people: [Person] {
        switch self {
        case .person(let person): [person]
        case .preset(let preset): preset.people
        }
    }
}

public struct PeopleSelection: Sendable {
    public private(set) var chips: [InviteChip]

    private var excluded: Set<String> = []

    public var presetPeople: [Person] {
        Preset.unique(chips.flatMap { chip in
            if case .preset(let preset) = chip { return preset.people }
            return []
        })
    }

    public var people: [Person] {
        Preset.unique(chips.flatMap { chip in
            switch chip {
            case .person(let person): [person]
            case .preset(let preset): preset.people.filter { !isExcluded($0) }
            }
        })
    }

    public func isExcluded(_ person: Person) -> Bool { excluded.contains(person.id) }

    public mutating func setExcluded(_ person: Person, _ value: Bool) {
        if value { excluded.insert(person.id) }
        else { excluded.remove(person.id) }
    }

    private mutating func pruneExclusions() {
        excluded.formIntersection(presetPeople.map(\.id))
    }

    public init(_ people: [Person] = []) {
        chips = Preset.unique(people).map(InviteChip.person)
    }

    public mutating func add(_ chip: InviteChip) {
        guard !chips.contains(where: { $0.id == chip.id }) else { return }
        chips.append(chip)
    }

    public mutating func remove(_ chip: InviteChip) {
        chips.removeAll { $0.id == chip.id }
        pruneExclusions()
    }

    public mutating func removeLast() -> Bool {
        guard chips.popLast() != nil else { return false }
        pruneExclusions()
        return true
    }
}

public enum RecordingMode: String, Codable, Sendable {
    case videoAndTranscript
    case off

    public init(automatic: Bool?, legacyVideo: Bool? = nil, legacyTranscript: Bool? = nil) {
        let enabled = automatic ?? (legacyVideo != false && legacyTranscript != false)
        self = enabled ? .videoAndTranscript : .off
    }
}

public struct MeetingDraft: Sendable {
    public let title: String
    public let start: Date
    public let duration: Int
    public let people: [Person]
    public let recordingMode: RecordingMode
    public let recordingLanguage: RecordingLanguage

    public init(title: String, start: Date, duration: Int, people: [Person],
                recordingMode: RecordingMode = .videoAndTranscript, recordingLanguage: RecordingLanguage = .german) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.start = start
        self.duration = duration
        self.people = Preset.unique(people)
        self.recordingMode = recordingMode
        self.recordingLanguage = recordingLanguage
    }
}

public struct CreatedMeeting: Codable, Sendable {
    public let eventID: String
    public let joinURL: URL
    public let recordAutomatically: Bool
    public let recordingMode: RecordingMode
    public let recordingLanguage: RecordingLanguage?
}

public struct MeetingError: LocalizedError, Sendable {
    public let errorDescription: String?

    public static func message(_ description: String) -> Self {
        Self(errorDescription: description)
    }
}

public struct RecordingPending: LocalizedError, Sendable {
    public let eventID: String
    public let joinURL: URL?
    public let reason: String
    public let recordingMode: RecordingMode
    public let recordingLanguage: RecordingLanguage

    public var errorDescription: String? {
        "The calendar event was created. Recording settings could not be confirmed for event \(eventID). \(reason)"
    }
}

public enum MeetingTime {
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) throws -> Date {
        if let date = wireDate(text) {
            guard date > now else { throw MeetingError.message("Choose a future start.") }
            return date
        }
        let fields = text.split(separator: " ", omittingEmptySubsequences: true)
        let clock = fields.last?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        guard (1...2).contains(fields.count), clock.count == 2,
              (1...2).contains(clock[0].count), clock[1].count == 2,
              let hour = Int(clock[0]), let minute = Int(clock[1]),
              (0...23).contains(hour), (0...59).contains(minute)
        else { throw formatError }
        let day: Date
        if fields.count == 1 {
            day = now
        } else if ["tomorrow", "morgen"].contains(fields[0].lowercased()) {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { throw formatError }
            day = tomorrow
        } else if ["today", "heute"].contains(fields[0].lowercased()) {
            day = now
        } else {
            let input = String(fields[0])
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            guard let parsed = formatter.date(from: input), formatter.string(from: parsed) == input else {
                throw formatError
            }
            day = parsed
        }
        let dayStart = calendar.startOfDay(for: day)
        guard let date = calendar.nextDate(after: dayStart.addingTimeInterval(-1),
                                           matching: DateComponents(hour: hour, minute: minute, second: 0),
                                           matchingPolicy: .strict),
              calendar.isDate(day, inSameDayAs: date)
        else { throw MeetingError.message("That local time does not exist on the selected day.") }
        guard date > now else {
            throw MeetingError.message("Choose a future start. Specify tomorrow or a date if needed.")
        }
        return date
    }

    static var formatError: MeetingError {
        .message("Use HH:mm, tomorrow HH:mm, yyyy-MM-dd HH:mm, or an ISO 8601 timestamp with an offset.")
    }

    static func wireDate(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let date = format.date(from: value) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: value)
    }
}
