import Foundation

#if canImport(FoundationModels) && !MEETING_CREATOR_UI_FIXTURE_BUILD
import FoundationModels
#endif

public enum OnDeviceSentence {
    public static var availability: String {
#if canImport(FoundationModels) && !MEETING_CREATOR_UI_FIXTURE_BUILD
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "available"
            case .unavailable(let reason): return String(describing: reason)
            }
        }
#endif
        return "requires Apple Intelligence"
    }

    public static var isAvailable: Bool { availability == "available" }

    public static func analyze(_ input: String, context: MeetingSentence, catalog: RecognitionCatalog) async throws -> RecognizedMeeting {
#if canImport(FoundationModels) && !MEETING_CREATOR_UI_FIXTURE_BUILD
        if #available(macOS 26, *), SystemLanguageModel.default.isAvailable {
            let session = LanguageModelSession(instructions: """
            Erstelle einen Meetingentwurf aus Satz und Katalog. Personen und Konten sind optional.
            Wenn niemand eingeladen wird, lasse alle Personenfelder leer.
            Erfinde keine Namen. Ein Titel ist keine eingeladene Person.
            """)
            let result = try await session.respond(to: catalog.prompt(input, context: context),
                                                    schema: appleSchema(catalog)).content
            let schedule = try RecognitionCatalog.Schedule(
                date: result.value(String?.self, forProperty: "date"),
                time: result.value(String?.self, forProperty: "time"),
                duration: result.value(Int?.self, forProperty: "duration"))
            let assignment = try RecognitionCatalog.Assignment(
                title: result.value(String.self, forProperty: "title"),
                people: result.value([String]?.self, forProperty: "people") ?? [],
                unknown: result.value([String]?.self, forProperty: "unknown") ?? [],
                presets: result.value([String]?.self, forProperty: "presets") ?? [],
                exclusions: result.value([String]?.self, forProperty: "excluded") ?? [],
                account: result.value(String?.self, forProperty: "account"),
                recording: result.value(Bool?.self, forProperty: "recording"))
            return try catalog.recognize(schedule, assignment, input: input, context: context)
        }
#endif
        throw MeetingError.message("Apple Intelligence ist nicht verfügbar.")
    }
}

#if canImport(FoundationModels) && !MEETING_CREATOR_UI_FIXTURE_BUILD
@available(macOS 26, *)
private func appleSchema(_ catalog: RecognitionCatalog) throws -> GenerationSchema {
    typealias Schema = DynamicGenerationSchema
    var fields: [Schema.Property] = [
        .init(name: "title", description: "Kurzer Titel des Themas", schema: .init(type: String.self)),
        .init(name: "date", description: "Datum YYYY-MM-DD. Morgen ist der nächste Kalendertag.",
              schema: .init(type: String.self), isOptional: true),
        .init(name: "time", description: "Beginn als HH:mm (24 h)", schema: .init(type: String.self), isOptional: true),
        .init(name: "duration", description: "Explizite Dauer in Minuten", schema: .init(type: Int.self), isOptional: true),
        .init(name: "unknown", description: "Nur wörtliche Namen unbekannter eingeladener Personen. Ohne ausdrückliche Einladung weglassen.",
              schema: .init(arrayOf: .init(type: String.self), maximumElements: 16), isOptional: true),
        .init(name: "recording", description: "Nur bei ausdrücklich genannter Aufzeichnungsoption",
              schema: .init(type: Bool.self), isOptional: true),
    ]
    for (name, description, IDs) in [
        ("people", "Direkt eingeladene bekannte Personen", catalog.personIDs),
        ("presets", "Ausdrücklich eingeladene Vorlagen", catalog.presetIDs),
        ("excluded", "Ausdrücklich ausgeschlossene Mitglieder gewählter Vorlagen", catalog.personIDs),
    ] where !IDs.isEmpty {
        let options = Schema(name: "\(name)ID", anyOf: IDs)
        fields.append(.init(name: name, description: description,
                            schema: .init(arrayOf: options, maximumElements: IDs.count), isOptional: true))
    }
    if !catalog.accountIDs.isEmpty {
        fields.append(.init(name: "account", description: "Ausdrücklich verlangter Absender",
                            schema: .init(name: "accountID", anyOf: catalog.accountIDs), isOptional: true))
    }
    return try GenerationSchema(root: .init(name: "AppleMeeting", properties: fields), dependencies: [])
}
#endif
