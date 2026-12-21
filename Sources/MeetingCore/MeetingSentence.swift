import Foundation

public struct SentenceFields: Encodable, Sendable {
    public var title = ""
    // Local calendar date and wall-clock time, independent of any UTC offset.
    public var date: String?
    public var time: String?
    public var duration: Int?
    public var attendees: [String] = []
    public var presets: [String] = []
    public var exclusions: [String] = []
    public var recording: Bool?

    public init() {}
}

public struct MeetingSentence: Sendable {
    public let now: Date
    public let calendar: Calendar

    public init(now: Date = .now, timeZone: TimeZone = .current) {
        self.now = now
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    private static let weekdays = ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]

    public func dayText(_ day: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func dayLabel(_ day: Date) -> String {
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                             to: calendar.startOfDay(for: day)).day ?? 0
        if (0...2).contains(offset) { return ["heute", "morgen", "übermorgen"][offset] }
        if (3...7).contains(offset) { return Self.weekdays[calendar.component(.weekday, from: day) - 1] }
        let parts = calendar.dateComponents([.day, .month, .year], from: day)
        return "\(parts.day ?? 0).\(parts.month ?? 0).\(parts.year ?? 0)"
    }

    public func day(from fields: SentenceFields) throws -> Date {
        guard let date = fields.date else { return calendar.startOfDay(for: now) }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, let value = localDate(year: parts[0], month: parts[1], day: parts[2]),
           dayText(value) == date { return value }
        throw MeetingError.message("Datum prüfen: „\(date)“.")
    }

    public func minutes(from fields: SentenceFields) throws -> Int? {
        guard let time = fields.time else { return nil }
        let parts = time.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
           parts.joined().utf8.allSatisfy({ (48...57).contains($0) }),
           let hour = Int(parts[0]), let minute = Int(parts[1]),
           (0...23).contains(hour), (0...59).contains(minute) { return hour * 60 + minute }
        throw MeetingError.message("Uhrzeit prüfen: „\(time)“.")
    }

    public func start(day: Date, minutes: Int) throws -> Date {
        let date = try localTime(day: day, minutes: minutes)
        guard date > now else { throw MeetingError.message("Beginn liegt in der Vergangenheit.") }
        return date
    }

    func localTime(day: Date, minutes: Int) throws -> Date {
        let parts = DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
        guard (0..<1440).contains(minutes),
              let date = calendar.nextDate(after: calendar.startOfDay(for: day).addingTimeInterval(-1),
                                           matching: parts, matchingPolicy: .strict),
              calendar.isDate(day, inSameDayAs: date) else {
            throw MeetingError.message("Diese lokale Uhrzeit gibt es an diesem Tag nicht.")
        }
        return date
    }

    func applyingEnd(_ end: String?, to fields: SentenceFields) throws -> SentenceFields {
        guard let end else { return fields }
        var endFields = SentenceFields()
        endFields.time = end
        guard let start = try minutes(from: fields), let finish = try minutes(from: endFields), finish > start else {
            throw MeetingError.message("Das Ende muss nach dem Beginn am selben Tag liegen.")
        }
        guard fields.duration == nil || fields.duration == finish - start else {
            throw MeetingError.message("Endzeit und Dauer passen nicht zusammen.")
        }
        var result = fields
        result.duration = finish - start
        return result
    }

    public static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }

    private func localDate(year: Int, month: Int, day: Int) -> Date? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }

    public func resolve(_ fields: SentenceFields, presets: [Preset], choices: [String: Person] = [:],
                        knownPeople: [Person] = [], search: @Sendable @escaping (String) async throws -> [Person]) async throws -> SentenceResolution {
        let day = try day(from: fields)
        let minutes = try minutes(from: fields)
        let duration = fields.duration ?? 30
        guard (1...1440).contains(duration) else { throw MeetingError.message("Dauer prüfen.") }
        var result = SentenceResolution(title: fields.title.trimmingCharacters(in: .whitespacesAndNewlines),
                                        day: day, minutes: minutes, duration: duration, recording: fields.recording)
        let names = Set(fields.attendees.filter { !Person.isAddress($0) })
        let directory = try await withThrowingTaskGroup(of: (String, [Person]).self) { group in
            for name in names { group.addTask { (name, try await search(name)) } }
            var matches: [String: [Person]] = [:]
            for try await (name, people) in group { matches[name] = people }
            return matches
        }
        for person in knownPeople { result.selection.add(.person(person)) }
        for (index, term) in fields.presets.enumerated() {
            if let preset = presets.first(where: { $0.name.caseInsensitiveCompare(term) == .orderedSame }) {
                result.selection.add(.preset(preset))
            } else {
                result.issues.append(.init(id: "preset-\(index)", term: term, candidates: [], exclusion: false))
            }
        }
        for (index, term) in fields.attendees.enumerated() {
            if Person.isAddress(term) {
                result.selection.add(.person(.init(name: term, email: term)))
            } else {
                let key = "invite-\(index)"
                let matches = Self.matches(term, in: directory[term, default: []])
                if let person = Self.pick(matches, choice: choices[key]) { result.selection.add(.person(person)) }
                else { result.issues.append(.init(id: key, term: term, candidates: matches, exclusion: false)) }
            }
        }
        for (index, term) in fields.exclusions.enumerated() {
            let key = "exclude-\(index)"
            let matches = result.selection.presetPeople.filter { $0.id == term.lowercased() }
            if let person = Self.pick(matches, choice: choices[key]) { result.selection.setExcluded(person, true) }
            else { result.issues.append(.init(id: key, term: fields.exclusions[index], candidates: matches, exclusion: true)) }
        }
        return result
    }

    private static func matches(_ term: String, in people: [Person]) -> [Person] {
        let unique = Preset.unique(people)
        let exact = unique.filter { $0.id == term.lowercased() || $0.name.caseInsensitiveCompare(term) == .orderedSame }
        return exact.isEmpty ? unique : exact
    }

    private static func pick(_ people: [Person], choice: Person?) -> Person? {
        if people.count == 1 { return people.first }
        return people.first { $0.id == choice?.id }
    }
}

public struct SentenceResolution: Sendable {
    public struct Issue: Identifiable, Sendable {
        public let id: String
        public let term: String
        public let candidates: [Person]
        public let exclusion: Bool

        public var message: String {
            if !candidates.isEmpty { return "„\(term)“ ist mehrdeutig." }
            return exclusion ? "„\(term)“ ist in keiner eingeladenen Gruppe." : "„\(term)“ wurde nicht gefunden."
        }
    }

    public var title: String
    public var day: Date
    public var minutes: Int?
    public var duration: Int
    public var recording: Bool?
    public var selection = PeopleSelection()
    public var issues: [Issue] = []

    public init(title: String = "", day: Date, minutes: Int? = nil, duration: Int = 30, recording: Bool? = nil) {
        self.title = title
        self.day = day
        self.minutes = minutes
        self.duration = duration
        self.recording = recording
    }

    private static func inviteTerm(_ term: String) -> String {
        term.contains(",") || term.contains("\"") || term.contains(" ") ? String(reflecting: term) : term
    }

    public func sentence(using context: MeetingSentence, recordingDefault: Bool = true) -> String {
        var fields: [String] = []
        if !title.isEmpty {
            fields.append(title)
        }
        fields.append(context.dayLabel(day))
        if let minutes { fields.append(MeetingSentence.clock(minutes)) }
        let invites = selection.chips.map { chip in
            switch chip {
            case .person(let person): person.email
            case .preset(let preset): Self.inviteTerm(preset.name)
            }
        }
        let inviteTerms = invites + issues.filter { !$0.exclusion }.map(\.term)
        if !inviteTerms.isEmpty { fields.append("mit " + inviteTerms.joined(separator: ", ")) }
        let excluded = selection.presetPeople.filter { selection.isExcluded($0) }
        let names = excluded.map { person in
            let sameName = selection.presetPeople.filter {
                $0.name.caseInsensitiveCompare(person.name) == .orderedSame
            }
            return sameName.count == 1 ? Self.inviteTerm(person.name) : person.email
        } + issues.filter(\.exclusion).map(\.term)
        if !names.isEmpty { fields.append("ohne " + names.joined(separator: ", ")) }
        var sentence = fields.joined(separator: " ") + ", \(duration) min"
        if recording == false { sentence += ", Aufzeichnung aus" }
        if recording == true && !recordingDefault { sentence += ", Aufzeichnung an" }
        return sentence
    }
}
