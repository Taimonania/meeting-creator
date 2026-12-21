import Foundation

public struct JevRecognition: Sendable {
    private let key: String
    private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(key: String, load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
        try await URLSession.shared.data(for: $0)
    }) {
        self.key = key
        self.load = load
    }

    public func checkConnection() async throws {
        var request = URLRequest(url: URL(string: "https://api.typesafe.ai/v1/models")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await load(request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw MeetingError.message("Keine Internetverbindung. Prüfe dein Netzwerk.")
            case .timedOut:
                throw MeetingError.message("Jev antwortet nicht rechtzeitig. Versuche es erneut.")
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                throw MeetingError.message("Jev ist nicht erreichbar. Prüfe dein Netzwerk.")
            default:
                throw MeetingError.message("Die Verbindung zu Jev ist fehlgeschlagen.")
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode
        switch status {
        case 200:
            guard let reply = try? JSONDecoder().decode(ModelCatalog.self, from: data), !reply.models.isEmpty else {
                throw MeetingError.message("Jev hat eine unerwartete Antwort geliefert.")
            }
        case 401, 403:
            throw MeetingError.message("Jev hat den Schlüssel abgelehnt. Prüfe oder ersetze ihn.")
        case 402:
            throw MeetingError.message("Kein Jev-Guthaben verfügbar. Prüfe dein TypeSafe-Konto.")
        case 429:
            throw MeetingError.message("Zu viele Anfragen an Jev. Versuche es später erneut.")
        default:
            throw MeetingError.message("Jev konnte die Verbindung gerade nicht bestätigen.")
        }
    }

    private static let model = "jev-1.16.0"
    private struct ModelCatalog: Decodable {
        let models: [Model]
        struct Model: Decodable { let name: String }
    }

    private struct Answer: Decodable { let choice: String?; let noul: Double? }
    private struct Reply: Decodable { let answers: [String: Answer] }

    public func analyze(_ input: String, context: MeetingSentence, catalog: RecognitionCatalog) async throws -> RecognizedMeeting {
        func choice(_ instruction: String, _ candidates: [String: String]) -> [String: Any] {
            ["type": "choice", "instructions": instruction, "criteria": candidates]
        }
        func yes(_ instruction: String) -> [String: Any] { ["type": "noul", "instructions": instruction] }
        let none = ["none": "Nicht angegeben"]
        let hours = Dictionary(uniqueKeysWithValues: (0..<24).map { (String($0), String($0)) })
        let minutes = Dictionary(uniqueKeysWithValues: (0..<60).map { (String($0), String($0)) })
        let weekdays = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]
        let year = context.calendar.component(.year, from: context.now)
        let words = input.split(whereSeparator: \.isWhitespace)
        func spans(_ maxWidth: Int, limit: Int) -> [String: String] {
            var result: [String: String] = [:]
            var seen = Set<String>()
            for width in 1...maxWidth where width <= words.count {
                for start in 0...(words.count - width) {
                    let span = words[start..<(start + width)].joined(separator: " ")
                        .trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?()„“"))
                    if !span.isEmpty, seen.insert(span).inserted { result["w\(result.count)"] = span }
                    if result.count == limit { return result }
                }
            }
            return result
        }
        let titles = spans(8, limit: 245)
        let unknowns = spans(4, limit: 200)
        var questions: [String: [String: Any]] = [
            "kind": choice("Welche Art von Datum steht im Satz?", [
                "today": "heute", "tomorrow": "morgen", "after": "übermorgen", "weekday": "Wochentag",
                "absolute": "Datum mit Tag und Monat", "none": "kein Datum",
            ]),
            "weekday": choice("Wochentag des tatsächlichen Termins",
                              Dictionary(uniqueKeysWithValues: weekdays.enumerated().map { (String($0.offset + 1), $0.element) })
                                .merging(none) { first, _ in first }),
            "week": choice("Bedeutung des Wochentags", ["next": "ausdrücklich nächste Kalenderwoche",
                "following": "kommender oder nächster Wochentag", "nearest": "gewöhnliche nächste passende Wiederholung"]),
            "day": choice("Kalendertag der absoluten Angabe", Self.numbers(1...31)),
            "month": choice("Kalendermonat der absoluten Angabe", Self.numbers(1...12)),
            "year": choice("Jahr der absoluten Angabe", Self.numbers((year - 1)...(year + 5))),
            "hour": choice("Explizite Beginnstunde (24 h). Umgangssprachliche Halbstunden auf Geschäftszeit beziehen.",
                           hours.merging(none) { first, _ in first }),
            "minute": choice("Explizite Beginnminute", minutes.merging(none) { first, _ in first }),
            "endHour": choice("Ausdrücklich genannte Endstunde (24 h)", hours.merging(none) { first, _ in first }),
            "endMinute": choice("Ausdrücklich genannte Endminute", minutes.merging(none) { first, _ in first }),
            "duration": choice("Explizite Dauer in Minuten. Bei ausdrücklichem Beginn und Ende Zeitspanne wählen.",
                               Self.numbers(1...240).merging(["range": "Beginn und Ende ausdrücklich genannt"]) { first, _ in first }),
            "title": choice("Wörtliche kurze Themenphrase ohne Zeitpunkt und Einladungsgrammatik",
                            titles.merging(none) { first, _ in first }),
            "recording": choice("Ausdrückliche Aufzeichnungsoption", ["on": "Aufzeichnen", "off": "Nicht aufzeichnen", "none": "Nicht angegeben"]),
        ]
        if !catalog.accounts.isEmpty {
            questions["account"] = choice("ID des ausdrücklich benannten Absenderkontos, auch in einem eigenen Satz. Kein Konto aus als Gruppe folgern.",
                Dictionary(uniqueKeysWithValues: zip(catalog.accountIDs, catalog.accounts.map(\.directoryName)))
                    .merging(none) { first, _ in first })
        }
        for (index, id) in catalog.personIDs.enumerated() {
            let person = catalog.people[index]
            questions["invite_" + id] = yes("Ist \(person.name) (\(id)) direkt eingeladen? Erkenne Tippfehler. Vorlagenmitglieder nie ableiten.")
            if !catalog.presets.isEmpty {
                questions["exclude_" + id] = yes("Ist \(person.name) (\(id)) ausdrücklich aus einer zur Einladung gewählten Vorlage ausgeschlossen?")
            }
        }
        for (index, id) in catalog.presetIDs.enumerated() {
            questions["invite_" + id] = yes("Soll die Vorlage \(catalog.presets[index].name) (\(id)) zur Einladung hinzugefügt werden? Nein, wenn sie nur Thema oder Beispiel ist.")
        }
        if !unknowns.isEmpty {
            for index in 1...2 {
                questions["unknown\(index)"] = choice("Unbekannte direkt eingeladene Person Nummer \(index) in Satzreihenfolge. Personen aus dem Katalog zählen nicht.",
                                                        unknowns.merging(none) { first, _ in first })
            }
        }
        var request = URLRequest(url: URL(string: "https://api.typesafe.ai/v1/systemone")!, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.model, "state": catalog.state(input, context: context), "questions": questions,
        ])
        let (data, response) = try await load(request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw MeetingError.message("Jev hat keine Meetingdaten geliefert.")
        }
        let answers = try JSONDecoder().decode(Reply.self, from: data).answers
        let valid = questions.allSatisfy { key, question in
            guard let answer = answers[key] else { return false }
            if let choices = question["criteria"] as? [String: String], let choice = answer.choice {
                return choices[choice] != nil
            }
            return question["type"] as? String == "noul" && (0...1).contains(answer.noul ?? -1)
        }
        guard valid else { throw MeetingError.message("Jev hat unvollständige oder ungültige Entscheidungen geliefert.") }
        func selected(_ key: String) -> String? {
            guard let answer = answers[key]?.choice, answer != "none" else { return nil }
            return answer
        }
        func value(_ key: String) -> Int? { selected(key).flatMap(Int.init) }
        func clock(_ h: String, _ m: String) -> Int? {
            value(h).map { $0 * 60 + (value(m) ?? 0) }
        }
        let start = clock("hour", "minute")
        let today = context.calendar.startOfDay(for: context.now)
        var date: Date?
        let kind = selected("kind")
        if let offset = ["today": 0, "tomorrow": 1, "after": 2][kind ?? ""] {
            date = context.calendar.date(byAdding: .day, value: offset, to: today)
        } else if kind == "weekday", let target = value("weekday"), (1...7).contains(target) {
            let todayIndex = (context.calendar.component(.weekday, from: today) + 5) % 7 + 1
            var offset = (target - todayIndex + 7) % 7
            if selected("week") == "next" { offset = 7 - todayIndex + target }
            else if offset == 0, selected("week") == "following" ||
                        start.flatMap({ try? context.start(day: today, minutes: $0) }) == nil && start != nil { offset = 7 }
            date = context.calendar.date(byAdding: .day, value: offset, to: today)
        } else if kind == "absolute", let day = value("day"), let month = value("month") {
            let current = context.calendar.dateComponents([.month, .day], from: today)
            let guessedYear = (month, day) < (current.month ?? 1, current.day ?? 1) ? year + 1 : year
            let raw = String(format: "%04d-%02d-%02d", value("year") ?? guessedYear, month, day)
            var fields = SentenceFields()
            fields.date = raw
            date = try context.day(from: fields)
        }
        var duration = value("duration")
        if selected("duration") == "range", let start, let end = clock("endHour", "endMinute"), end > start {
            duration = end - start
        }
        let persons = catalog.personIDs.filter { answers["invite_" + $0]?.noul ?? 0 >= 0.65 }
        let presets = catalog.presetIDs.filter { answers["invite_" + $0]?.noul ?? 0 >= 0.75 }
        let exclusions = catalog.personIDs.filter { id in
            guard answers["exclude_" + id]?.noul ?? 0 >= 0.75, let index = catalog.personIDs.firstIndex(of: id) else { return false }
            return presets.contains { presetID in
                guard let p = catalog.presetIDs.firstIndex(of: presetID) else { return false }
                return catalog.presets[p].people.contains { $0.id == catalog.people[index].id }
            }
        }
        let unknown = [selected("unknown1"), selected("unknown2")].compactMap { $0.flatMap { unknowns[$0] } }
        let labels = persons.compactMap { id in catalog.personIDs.firstIndex(of: id).map { catalog.people[$0].name } } + unknown
        let title = selected("title").flatMap { titles[$0] } ?? (labels.isEmpty ? "" : "Treffen mit " + labels.joined(separator: " und "))
        let recording = selected("recording").flatMap { ["on": true, "off": false][$0] }
        return try catalog.recognize(.init(date: date.map(context.dayText), time: start.map(MeetingSentence.clock), duration: duration),
            .init(title: title, people: persons, unknown: unknown, presets: presets, exclusions: exclusions,
                  account: selected("account"), recording: recording), input: input, context: context)
    }

    private static func numbers(_ range: ClosedRange<Int>) -> [String: String] {
        Dictionary(uniqueKeysWithValues: range.map { (String($0), String($0)) }).merging(["none": "Nicht angegeben"]) { first, _ in first }
    }
}
