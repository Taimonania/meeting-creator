import Foundation

public struct RecognitionCatalog: Sendable {
    public let accounts: [MeetingAccount]
    public let presets: [Preset]
    public let people: [Person]

    public init(accounts: [MeetingAccount] = [], presets: [Preset], people: [Person] = []) {
        self.accounts = accounts
        self.presets = presets
        self.people = Preset.unique(people + presets.flatMap(\.people))
    }

    var accountIDs: [String] { accounts.indices.map { "a\($0)" } }
    var presetIDs: [String] { presets.indices.map { "v\($0)" } }
    var personIDs: [String] { people.indices.map { "p\($0)" } }

    func state(_ sentence: String, context: MeetingSentence) -> [String: Any] {
        let clock = context.calendar.dateComponents([.hour, .minute], from: context.now)
        return [
            "heute": context.dayText(context.now),
            "wochentag": context.calendar.component(.weekday, from: context.now),
            "uhrzeit": MeetingSentence.clock((clock.hour ?? 0) * 60 + (clock.minute ?? 0)),
            "zeitzone": context.calendar.timeZone.identifier,
            "konten": zip(accountIDs, accounts).map { ["id": $0, "name": $1.directoryName, "adresse": $1.username] },
            "vorlagen": zip(presetIDs, presets).map { id, preset in
                ["id": id, "name": preset.name, "personen": preset.people.compactMap { person in
                    people.firstIndex { $0.id == person.id }.map { personIDs[$0] }
                }] as [String: Any]
            },
            "personen": zip(personIDs, people).map { ["id": $0, "name": $1.name, "adresse": $1.email] },
            "satz": sentence,
        ]
    }

    public struct Schedule: Codable, Sendable {
        public var d: String?
        public var t: String?
        public var m: Int?
        public init(date: String? = nil, time: String? = nil, duration: Int? = nil) {
            d = date; t = time; m = duration
        }
    }

    public struct Assignment: Codable, Sendable {
        public var s: String
        public var p: [String]
        public var u: [String]
        public var v: [String]
        public var x: [String]
        public var a: String?
        public var r: Bool?
        public init(title: String, people: [String] = [], unknown: [String] = [], presets: [String] = [],
                    exclusions: [String] = [], account: String? = nil, recording: Bool? = nil) {
            s = title; p = people; u = unknown; v = presets; x = exclusions; a = account; r = recording
        }
    }

    package enum Part { case schedule, assignment }

    package func schema(_ part: Part) throws -> String {
        func field(_ type: Any, _ description: String) -> [String: Any] { ["type": type, "description": description] }
        func ids(_ description: String) -> [String: Any] {
            ["type": "array", "items": ["type": "string"], "description": description]
        }
        let properties: [String: Any]
        switch part {
        case .schedule:
            properties = [
                "d": field(["string", "null"], "Explizites lokales Datum YYYY-MM-DD. Nächste Woche beginnt Montag. Sonst null."),
                "t": field(["string", "null"], "Expliziter Beginn HH:mm (24 h). Umgangssprachliche Halbstunden auf Geschäftszeit beziehen. Sonst null."),
                "m": field(["integer", "null"], "Explizite Dauer in Minuten oder Differenz einer Start-Ende-Spanne. Sonst null."),
            ]
        case .assignment:
            properties = [
                "s": field("string", "Kurzes wörtliches Thema ohne Uhrzeit oder Einladungsgrammatik. Sonst Treffen mit den Eingeladenen."),
                "p": ids("IDs direkt eingeladener bekannter Personen. Tippfehler zuordnen. Mitglieder einer Vorlage nicht automatisch aufnehmen."),
                "u": ["type": "array", "items": ["type": "string"], "maxItems": 16,
                      "description": "Wörtliche Namen unbekannter direkt Eingeladener. Verneinte oder ersetzte Personen weglassen."],
                "v": ids("IDs tatsächlich zur Einladung gewählter Vorlagen. Namen im Thema oder Beispiel zählen nicht."),
                "x": ids("IDs ausdrücklich aus gewählten Vorlagen ausgeschlossener Personen. Ohne Vorlage leer."),
                "a": field(["string", "null"], "ID des ausdrücklich gewünschten Absenderkontos, auch in einem separaten Satz. Sonst null."),
                "r": field(["boolean", "null"], "Aufzeichnung nur bei ausdrücklicher Angabe als true oder false. Sonst null."),
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false,
        ], options: .sortedKeys)
        return String(decoding: data, as: UTF8.self)
    }

    package func prompt(_ input: String, context: MeetingSentence) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: state(input, context: context), options: .sortedKeys)
        return "Extrahiere aus dem Satz einen Kalenderentwurf. Ordne Personen, Vorlagen und Absender dem Katalog zu.\n"
            + String(decoding: data, as: UTF8.self)
    }

    public func recognize(_ schedule: Schedule, _ assignment: Assignment,
                          input: String, context: MeetingSentence) throws -> RecognizedMeeting {
        func mapped<T>(_ ids: [String], _ keys: [String], _ values: [T]) throws -> [T] {
            try ids.map { id in
                guard let index = keys.firstIndex(of: id) else {
                    throw MeetingError.message("Die Analyse hat eine unbekannte Zuordnung geliefert.")
                }
                return values[index]
            }
        }
        let account = if let accountID = assignment.a {
            try mapped([accountID], accountIDs, accounts).first
        } else { nil as MeetingAccount? }
        let known = try mapped(assignment.p, personIDs, people)
        let selected = try mapped(assignment.v, presetIDs, presets)
        let excluded = try mapped(assignment.x, personIDs, people)
        let source = input.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard assignment.u.count <= 16 else { throw MeetingError.message("Zu viele nicht zugeordnete Namen.") }
        for unknown in assignment.u {
            guard !unknown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  source.contains(unknown.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)) else {
                throw MeetingError.message("Ein nicht zugeordneter Name steht nicht im Satz.")
            }
        }
        let members = Set(selected.flatMap(\.people).map(\.id))
        guard excluded.allSatisfy({ members.contains($0.id) }) else {
            throw MeetingError.message("Ein Ausschluss gehört zu keiner ausgewählten Vorlage.")
        }
        var fields = SentenceFields()
        fields.title = assignment.s
        fields.date = schedule.d
        fields.time = schedule.t
        fields.duration = schedule.m
        fields.attendees = assignment.u
        fields.presets = selected.map(\.name)
        fields.exclusions = excluded.map(\.id)
        fields.recording = assignment.r
        _ = try context.day(from: fields)
        _ = try context.minutes(from: fields)
        guard (1...1440).contains(fields.duration ?? 30) else { throw MeetingError.message("Dauer prüfen.") }
        return RecognizedMeeting(fields: fields, knownPeople: known, account: account)
    }
}

public struct RecognizedMeeting: Sendable {
    public let fields: SentenceFields
    public let knownPeople: [Person]
    public let account: MeetingAccount?

    public init(fields: SentenceFields, knownPeople: [Person] = [], account: MeetingAccount? = nil) {
        self.fields = fields
        self.knownPeople = knownPeople
        self.account = account
    }
}
