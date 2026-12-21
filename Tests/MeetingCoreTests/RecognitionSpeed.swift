import Foundation
import MeetingCore

private struct Fixture {
    let line: String
    let expected: [String]

    init(_ line: String, _ title: String, _ date: String = "", _ time: String = "",
         _ duration: String = "", _ people: String = "", _ presets: String = "",
         _ sender: String = "", _ excluded: String = "", _ recording: String = "") {
        self.line = line
        expected = [title, date, time, duration, people, presets, sender, excluded, recording]
    }


}

private let fixtures: [Fixture] = [
    .init("Nela um 16:30 treffen wegen Release", "Release", "", "16:30", "", "Nela"),
    .init("Morgen um 9 mit Ivo zur Abnahme der Startseite", "Abnahme der Startseite", "2026-12-22", "09:00", "", "Ivo"),
    .init("Budgetrunde übermorgen um 14:15 mit Nela und Ivo, 45 min als Firma B", "Budgetrunde", "2026-12-23", "14:15", "45", "Ivo|Nela", "", "Firma B"),
    .init("Rückblick Freitag 10:00 mit Team Alle ohne Nela, 30 min", "Rückblick", "2026-12-25", "10:00", "30", "", "Team Alle", "", "Nela"),
    .init("Am 29.12. von 13:15 bis 14:00 mit Ivo wegen Fahrplan", "Fahrplan", "2026-12-29", "13:15", "45", "Ivo"),
    .init("Morgen um 11 Nela anrufen", "Treffen mit Nela", "2026-12-22", "11:00", "", "Nela"),
    .init("Sprintplanung am Dienstag um 9 Uhr mit Studio Team als Firma A", "Sprintplanung", "2026-12-22", "09:00", "", "", "Studio Team", "Firma A"),
    .init("Kartenentwurf morgen um halb zehn mit Nela", "Kartenentwurf", "2026-12-22", "09:30", "", "Nela"),
    .init("Materialprüfung 2027-01-08 15:00 mit ivo@example.invalid", "Materialprüfung", "2027-01-08", "15:00", "", "ivo@example.invalid"),
    .init("Probelauf heute um 17 Uhr für eine halbe Stunde mit Ivo", "Probelauf", "2026-12-21", "17:00", "30", "Ivo"),
    .init("Kalkulation Mittwoch 08:15 mit Nela, 1,5 h, Aufzeichnung aus", "Kalkulation", "2026-12-23", "08:15", "90", "Nela", "", "", "", "aus"),
    .init("Angebot übermorgen um 10:30 mit Studio Team und Ivo", "Angebot", "2026-12-23", "10:30", "", "Ivo", "Studio Team"),
    .init("Bitte morgen Nela und Ivo um 13 Uhr zur Wegplanung einladen", "Wegplanung", "2026-12-22", "13:00", "", "Ivo|Nela"),
    .init("Skizzenkritik als Firma B", "Skizzenkritik", "", "", "", "", "", "Firma B"),
    .init("Nachbesprechung am 07.01.2027 um 11:05 mit Zora für 20 min", "Nachbesprechung", "2027-01-07", "11:05", "20", "Zora"),
    .init("Vorschau der Vorlage Studio Team morgen 11:00 mit Nela", "Vorschau der Vorlage Studio Team", "2026-12-22", "11:00", "", "Nela"),
    .init("Montag um 16:00 mit Ivo wegen Freigabe am selben Tag", "Freigabe", "2026-12-21", "16:00", "", "Ivo"),
    .init("Heute um 14:30 mit Nela und Team Alle, Aufzeichnung an", "Treffen mit Nela und Team Alle", "2026-12-21", "14:30", "", "Nela", "Team Alle", "", "", "an"),
    .init("Audit 15:00 mit Studio Team, ohne Zora, 25 min als Firma B", "Audit", "", "15:00", "25", "", "Studio Team", "Firma B", "Zora"),
    .init("Übermorgen um 9 Uhr mit Ivo statt mit Nela wegen Textfreigabe", "Textfreigabe", "2026-12-23", "09:00", "", "Ivo"),
]

// Independent set. The benchmark variants receive only the sentences, never these labels.
private let holdoutFixtures: [Fixture] = [
    .init("Am Donnerstag um halb drei ein UX Review mit Nela", "UX Review", "2026-12-24", "14:30", "", "Nela"),
    .init("Sync nächste Woche Dienstag um 10:15 mit Ivo", "Sync", "2026-12-29", "10:15", "", "Ivo"),
    .init("Roadmap Check übermorgen gegen 11 Uhr, Zora bitte dazu", "Roadmap Check", "2026-12-23", "11:00", "", "Zora"),
    .init("Fehlrcheck morgn 14:25 mit Ivo", "Fehlrcheck", "2026-12-22", "14:25", "", "Ivo"),
    .init("Go-live Fr. 09:05, für 25 Minuten, mit Nela und Zora", "Go-live", "2026-12-25", "09:05", "25", "Nela|Zora"),
    .init("Release retro am kommenden Samstag von 10 bis 11:15 mit Team Alle", "Release retro", "2026-12-26", "10:00", "75", "", "Team Alle"),
    .init("Slot für die Übergabe nächsten Montag 16:45, bitte Studio Team einladen, als Firma B", "Übergabe", "2026-12-28", "16:45", "", "", "Studio Team", "Firma B"),
    .init("Zora bitte weder einladen noch erwähnen. Onboarding am 4.1. um 09:00 mit Ivo", "Onboarding", "2027-01-04", "09:00", "", "Ivo"),
    .init("12.01.2027, 13.30 Uhr, QA Hand-off mit Zora für 90 Minuten", "QA Hand-off", "2027-01-12", "13:30", "90", "Zora"),
    .init("Demo der Vorlage Team Alle morgen 11:20 mit Zora, bitte nicht aufzeichnen", "Demo der Vorlage Team Alle", "2026-12-22", "11:20", "", "Zora", "", "", "", "aus"),
    .init("Übermorgen um 16 Uhr Interview mit ivo@example.invalid als Firma A", "Interview", "2026-12-23", "16:00", "", "ivo@example.invalid", "", "Firma A"),
    .init("Kickoff Do 8 Uhr mit Team Alle und Studio Team, ohne Ivo und Zora", "Kickoff", "2026-12-24", "08:00", "", "", "Studio Team|Team Alle", "", "Ivo|Zora"),
    .init("Dienstag halb neun mit Nela zur Fehleranalyse, 3/4 Stunde", "Fehleranalyse", "2026-12-22", "08:30", "45", "Nela"),
    .init("Nela morgen 10:10 fürs Monitoring dazuholen; recording on", "Monitoring", "2026-12-22", "10:10", "", "Nela", "", "", "", "an"),
    .init("Follow-up heute 17 Uhr mit Nella und Ivo für 20 min", "Follow-up", "2026-12-21", "17:00", "20", "Ivo|Nela"),
    .init("Nächste Woche Mittwoch nur Zora, nicht Ivo, zum Deployment um 12:00", "Deployment", "2026-12-30", "12:00", "", "Zora"),
    .init("Die Retrospektive auf morgen 15 Uhr legen, mit Studio Team außer Zora, 1 Stunde", "Retrospektive", "2026-12-22", "15:00", "60", "", "Studio Team", "", "Zora"),
    .init("Planung als Arbeitsgruppe heute um 18:20 mit Ivo", "Planung als Arbeitsgruppe", "2026-12-21", "18:20", "", "Ivo"),
    .init("Übermorgen um 17.45 die Hardware-Abnahme mit Nela auf eine Viertelstunde ansetzen", "Hardware-Abnahme", "2026-12-23", "17:45", "15", "Nela"),
    .init("Budget review with Zora am Freitag um 10:35, 40 minutes als Firma B", "Budget review", "2026-12-25", "10:35", "40", "Zora", "", "Firma B"),
    .init("Fotowalk Sonntag 14:00–15:30 mit Zora; keine Aufzeichnung", "Fotowalk", "2026-12-27", "14:00", "90", "Zora", "", "", "", "aus"),
    .init("Mi. 10:05 mit Ivo zur Vertragsprüfung, Dauer noch offen", "Vertragsprüfung", "2026-12-23", "10:05", "", "Ivo"),
    .init("Übermorgen Teem Alle zur Release-Planung um 14 Uhr holen", "Release-Planung", "2026-12-23", "14:00", "", "", "Team Alle"),
    .init("Kein Studio Team; nur Nela zum Abschlussgespräch am 8. Januar 2027 um 9 Uhr", "Abschlussgespräch", "2027-01-08", "09:00", "", "Nela"),
    .init("Design review morgen Nachmittag mit Ivo", "Design review", "2026-12-22", "", "", "Ivo"),
]

// Colloquial check written after the catalogue and typed-decision variants were fixed.
private let looseFixtures: [Fixture] = [
    .init("Kannst du Ivo morgen gegen halb vier für eine Dreiviertelstunde zum Abnahmegespräch dazuholen?", "Abnahmegespräch", "2026-12-22", "15:30", "45", "Ivo"),
    .init("Lass uns nächste Woche Donnerstag um 11:10 mal über die Rückläufer reden. Nela und Zora sollen dazukommen.", "Rückläufer", "2026-12-31", "11:10", "", "Nela|Zora"),
    .init("Die Vorlage Studio Team ist nur das Thema. Heute um 17:20 will ich mit Ivo über die Vorlage Studio Team reden.", "Vorlage Studio Team", "2026-12-21", "17:20", "", "Ivo"),
    .init("Morgen wird nix, aber mach doch Freitag um halb elf mit Zora einen Termin zur Materialauswahl. Bitte ohne Mitschnitt.", "Materialauswahl", "2026-12-25", "10:30", "", "Zora", "", "", "", "aus"),
    .init("Hey, fürs Quick Review übermorgn um 13 Uhr wär's gut, wenn Nella und Team Alle dabei sind. 20 minutes reichen.", "Quick Review", "2026-12-23", "13:00", "20", "Nela", "Team Alle"),
    .init("Können wir am 30.12.2026 von 9:15 bis zehn mit Zora über die Prüfliste reden? Schick das als Firma B raus.", "Prüfliste", "2026-12-30", "09:15", "45", "Zora", "", "Firma B"),
    .init("Fürs Layoutfeedback Mittwoch um 16 bitte Studio Team einplanen, aber Zora diesmal rauslassen. Eine halbe Stunde passt.", "Layoutfeedback", "2026-12-23", "16:00", "30", "", "Studio Team", "", "Zora"),
    .init("Ich brauche heute um 15 Uhr den Termin zur Kostenprüfung. Ivo soll rein, Nela bitte nicht; nimm's auf, als Firma A", "Kostenprüfung", "2026-12-21", "15:00", "", "Ivo", "", "Firma A", "", "an"),
]

// Directory-only identities. The model catalogue deliberately excludes them.
private let directoryFixtures: [Fixture] = [
    .init("Kannst du für die Freigabe am Donnerstag um 14:30 Nela und Jorin Fenn dazuholen? 20 Minuten reichen. Bitte als Firma B.", "Freigabe", "2026-12-24", "14:30", "20", "Jorin Fenn|Nela", "", "Firma B"),
    .init("Morgen um halb drei hätte ich gern Mavie Kern und Sibel Dorn beim Design Review. Schick das als Firma A raus.", "Design Review", "2026-12-22", "14:30", "", "Mavie Kern|Sibel Dorn", "", "Firma A"),
    .init("Lass uns nächste Woche Dienstag um 10 die Vorlage Team Alle besprechen. Nur Jorin Fenn einladen, als Firma B", "Vorlage Team Alle", "2026-12-29", "10:00", "", "Jorin Fenn", "", "Firma B"),
    .init("Her mit Ivo und Sibel Dorn: für den Team-Check übermorgen um 9 für eine halbe Stunde. Keine Aufnahme, bitte.", "Team-Check", "2026-12-23", "09:00", "30", "Ivo|Sibel Dorn", "", "", "", "aus"),
]


private let context = MeetingSentence(now: ISO8601DateFormatter().date(from: "2026-12-21T09:00:00Z")!,
                                     timeZone: TimeZone(identifier: "Europe/Berlin")!)

@MainActor
private final class BenchmarkCapture {
    var preview: Double?
    var final: Double?
    var previewScore = "ERROR"
    var finalScore = "ERROR"
}

@MainActor
func recognitionSpeed(_ args: [String]) async throws {
    let binary = await SentenceRecognition.findClaude()
    guard let binary, await SentenceRecognition.login(binary)?.usesSubscription == true else {
        throw MeetingError.message("A Claude subscription login is required.")
    }
    let claude = WarmClaude(executable: binary)
    defer { claude.shutdown() }
    await claude.warm()
    let jev = ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"].flatMap { $0.isEmpty ? nil : JevRecognition(key: $0) }
    let accounts = ["Firma A", "Firma B"].map { label in
        MeetingAccount(selection: .init(accountID: label, tenantID: UUID()), username: "\(label.last!)@example.invalid",
                       organization: label)
    }
    let people = ["Nela", "Ivo", "Zora"].map { Person(name: $0, email: "\($0.lowercased())@example.invalid") }
    let presets = [try Preset(name: "Team Alle", people: Array(people.prefix(2))),
                   try Preset(name: "Studio Team", people: [people[2]])]
    let catalog = RecognitionCatalog(accounts: accounts, presets: presets, people: people)
    let directory = people + ["Jorin Fenn", "Sibel Dorn", "Mavie Kern"].map {
        Person(name: $0, email: "\($0.lowercased().replacingOccurrences(of: " ", with: "."))@example.invalid")
    }
    let sample = args.contains("directory") ? directoryFixtures : args.contains("loose") ? looseFixtures : holdoutFixtures
    for (index, fixture) in sample.enumerated() {
        let start = ContinuousClock.now
        let capture = BenchmarkCapture()
        let input = fixture.line
        let http = GraphHTTP(token: "fixture") { request in
            try await Task.sleep(for: .milliseconds(120))
            guard let url = request.url, url.host == "graph.microsoft.com", url.path == "/v1.0/users" else {
                throw MeetingError.message("Unexpected Fixture Graph route")
            }
            let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "$filter" })?.value ?? ""
            let terms = filter.split(separator: "'", omittingEmptySubsequences: false).enumerated()
                .filter { $0.offset % 2 == 1 }.map { $0.element.lowercased() }
            let rows = directory.filter { person in
                terms.contains { person.name.lowercased().hasPrefix($0) || person.email.hasPrefix($0) }
            }.map { ["displayName": $0.name, "mail": $0.email] }
            return (try JSONSerialization.data(withJSONObject: ["value": rows]),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let service = MeetingService(send: { try await http.send($0) })
        let quick: RecognitionPipeline.Analyze? = if let jev {
            { try await jev.analyze(input, context: context, catalog: catalog) }
        } else { nil }
        func score(_ meeting: RecognizedMeeting, _ draft: SentenceResolution) -> String {
            guard draft.issues.isEmpty else { return "ERROR" }
            let fields = meeting.fields
            func join(_ terms: [String]) -> String { terms.map { $0.lowercased() }.sorted().joined(separator: "|") }
            let direct = draft.selection.chips.compactMap { chip -> String? in
                if case .person(let person) = chip { return person.name }
                return nil
            }
            let groups = draft.selection.chips.compactMap { chip -> String? in
                if case .preset(let preset) = chip { return preset.name }
                return nil
            }
            let exclusions = draft.selection.presetPeople.filter { draft.selection.isExcluded($0) }.map(\.name)
            let actual = [draft.title, fields.date ?? "", draft.minutes.map(MeetingSentence.clock) ?? "",
                          fields.duration.map(String.init) ?? "", join(direct), join(groups),
                          meeting.account?.directoryName ?? "", join(exclusions),
                          fields.recording.map { $0 ? "an" : "aus" } ?? ""]
            var expected = fixture.expected
            expected[4] = expected[4].replacingOccurrences(of: "ivo@example.invalid", with: "Ivo")
            return zip(actual, expected).map { $0.caseInsensitiveCompare($1) == .orderedSame ? "=" : "!" }.joined()
        }
        try await Task.sleep(for: .milliseconds(200))
        let session = Task { try await Task.sleep(for: .milliseconds(90)) }
        defer { session.cancel() }
        try await RecognitionPipeline.run(quick: quick, detailed: {
            try await claude.analyze(input, context: context, catalog: catalog)
        }, apple: nil) { event in
            let meeting: RecognizedMeeting
            let detailed: Bool
            switch event {
            case .preview(let output): meeting = output; detailed = false
            case .final(let output, _): meeting = output; detailed = true
            case .phase: return
            }
            if meeting.fields.attendees.contains(where: { !Person.isAddress($0) }) {
                if let account = meeting.account, account != accounts[0] {
                    try await Task.sleep(for: .milliseconds(90))
                } else {
                    try await session.value
                }
            }
            let draft = try await context.resolve(meeting.fields, presets: catalog.presets,
                                                   knownPeople: meeting.knownPeople, search: service.search)
            let elapsed = start.duration(to: .now).components
            let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
            if detailed {
                capture.final = ms
                capture.finalScore = score(meeting, draft)
            } else {
                capture.preview = ms
                capture.previewScore = score(meeting, draft)
            }
        }
        let preview = capture.preview.map { String(format: "%.2f", $0) } ?? "-"
        let final = capture.final.map { String(format: "%.2f", $0) } ?? "-"
        print("\(index + 1)\t\(preview)\t\(final)\t\(capture.previewScore)\t\(capture.finalScore)")
        fflush(nil)
    }
}
