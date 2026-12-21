import Foundation
import MeetingCore

enum RecognitionFixture {
    enum JevCard: String {
        case empty, saved, checking, connected, failed
    }

    #if DEBUG
    @MainActor
    static func verifyKeychain(_ step: String) throws {
        let account = "Jev.fixture.roundtrip"
        let first = "fixture-jev-abcd"
        let replacement = "replacement-jev-wxyz"
        switch step {
        case "write":
            guard try RecognitionPreferences.readKey(account: account) == nil else {
                throw MeetingError.message("The fixture keychain item already exists.")
            }
            do {
                try RecognitionPreferences.saveKey(first, account: account)
                guard try RecognitionPreferences.readKey(account: account) == first else {
                    throw MeetingError.message("The fixture key could not be read after insert.")
                }
                try RecognitionPreferences.saveKey(replacement, account: account)
                guard try RecognitionPreferences.readKey(account: account) == replacement else {
                    throw MeetingError.message("The fixture key could not be read after update.")
                }
            } catch {
                try RecognitionPreferences.deleteKey(account: account)
                throw error
            }
            print("Fixture key inserted, read and replaced in the data-protection keychain.")
        case "reopen":
            let restored = try RecognitionPreferences.readKey(account: account)
            try RecognitionPreferences.deleteKey(account: account)
            guard restored == replacement, try RecognitionPreferences.readKey(account: account) == nil else {
                throw MeetingError.message("The fixture key could not be reopened or removed.")
            }
            print("Fixture key reopened in a new process and removed from the keychain.")
        case "presence":
            let present = try RecognitionPreferences.readKey() != nil
            print(present ? "Production Jev key present and readable." : "No production Jev key found in this keychain.")
        default:
            throw MeetingError.message("Choose write, reopen or presence for the Jev keychain test.")
        }
    }
    #endif
    enum Mode: String, CaseIterable {
        case waiting, running, preview, corrected, done, failed, quickFailed, skipped

        var progress: RecognitionProgress {
            var progress = RecognitionProgress()
            switch self {
            case .waiting: break
            case .running: progress.quick = .running; progress.detailed = .running
            case .preview: progress.quick = .done; progress.detailed = .running
            case .corrected, .done: progress.quick = .done; progress.detailed = .done
            case .failed: progress.quick = .done; progress.detailed = .failed
            case .quickFailed: progress.quick = .failed; progress.detailed = .done
            case .skipped: progress.quick = .skipped; progress.detailed = .done
            }
            return progress
        }
    }

    static func analyze(_ sentence: String, context: MeetingSentence, catalog: RecognitionCatalog) throws -> RecognizedMeeting {
        var fields = SentenceFields()
        fields.date = context.dayText(context.calendar.date(byAdding: .day, value: 1, to: context.now) ?? context.now)
        let account: String?
        switch sentence {
        case "UI B morgen 13:30 mit Team Alle":
            fields.title = "UI B"; fields.time = "13:30"; fields.presets = ["Team Alle"]; account = nil
        case "UI B morgen 13:30 mit Team Alle und Anna als Firma B":
            fields.title = "UI B"; fields.time = "13:30"; fields.presets = ["Team Alle"]
            fields.attendees = ["anna@firma-a.example.invalid"]; account = "Firma B"
        case "UI A morgen 14:30 als Firma A":
            fields.title = "UI A"; fields.time = "14:30"; account = "Firma A"
        case SentenceFixture.one.text, SentenceFixture.four.text, SentenceFixture.six.text:
            fields.title = "Sprint Review"; fields.time = "10:00"; fields.presets = ["Team Alle"]; account = nil
        default:
            throw MeetingError.message("Kein Ergebnis für diesen Beispielsatz.")
        }
        return RecognizedMeeting(fields: fields, account: catalog.accounts.first { $0.directoryName == account })
    }
}
