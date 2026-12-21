import Darwin
import Foundation
import MeetingCore

@main
struct MeetingCreatorEntry {
    @MainActor
    static func main() {
        var arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
        #if DEBUG
        if arguments.first == "--ui-test-jev-keychain", arguments.count == 2 {
            do {
                try RecognitionFixture.verifyKeychain(arguments[1])
                return
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
        }
        if arguments.first == "--account-fixture" {
            do {
                guard arguments.count >= 3 else { throw MeetingError.message("Provide a fixture directory and command.") }
                AccountFixture.current = try AccountFixture(directory: URL(fileURLWithPath: arguments[1], isDirectory: true))
                arguments.removeFirst(2)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
        }
        #endif
        if arguments.first == "--ui-test" {
            do {
                try MeetingCreatorApp.main(testOptions: UITestOptions(arguments: arguments.dropFirst()))
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if arguments.first == "probe-accounts" {
            Task { @MainActor in
                do {
                    try Commands.require(Array(arguments.dropFirst()), count: 0)
                    try await Authentication(readOnlyProbe: true).probeAccounts()
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data("Account probe failed (\((error as NSError).code)).\n".utf8))
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        if !Authentication.usesAccountFixture {
            do { try ApplicationMigration.prepare() }
            catch { NSLog("Could not migrate Meeting Bar data: %@", error.localizedDescription) }
        }
        guard !arguments.isEmpty else {
            MeetingCreatorApp.main()
            return
        }
        Task { @MainActor in
            do {
                try await Commands.run(Array(arguments))
                exit(EXIT_SUCCESS)
            } catch {
                FileHandle.standardError.write(Data((Authentication.message(error) + "\n").utf8))
                exit(EXIT_FAILURE)
            }
        }
        dispatchMain()
    }
}

@MainActor
enum Commands {
    static let help = """
    MeetingCreator
      create --title TEXT --start TIME [--duration MINUTES] [--attendee NAME_OR_EMAIL]... [--preset NAME]... [--record-automatically true|false]
      create --sentence TEXT [--record-automatically true|false]
      search NAME
      presets
      mcp
      probe-accounts (read-only diagnostics for each locally cached account)
      smoke-test EXPECTED_SIGN_IN_EMAIL [--recording-language TAG]
    TIME accepts HH:mm today, tomorrow HH:mm, yyyy-MM-dd HH:mm, or ISO 8601 with an offset.
    Automatic recording and transcription default to on. Use --record-automatically false to opt out.
    Legacy --record-video and --record-transcript options are accepted in v0.1.4. Either false opts out.
    Use --recording-language TAG with create to override the Meetings preference (de-DE by default).
    Use --account UPN with create, search, presets or smoke-test to override the active account.
    Sign in from the MeetingCreator menu before making Graph calls.
    """

    static func run(_ arguments: [String]) async throws {
        let (positional, account) = try accountOption(Array(arguments.dropFirst()))
        switch arguments.first {
        case "help", "--help", "-h": print(help)
        case "mcp":
            try require(positional, count: 0)
            guard account == nil else { throw MeetingError.message("Pass account to each MCP tool call.") }
            await MCP.run()
        case "create":
            let input = try parseCreate(positional)
            let result = try await Authentication().create(input, upn: account)
            try output(result)
        case "search":
            try require(positional, count: 1)
            try await output(Authentication().search(positional[0], upn: account))
        case "presets":
            try require(positional, count: 0)
            let authentication = try Authentication()
            if let account { try authentication.requireCachedAccount(upn: account) }
            try output(authentication.globalStore().presets())
        case "smoke-test":
            let language: RecordingLanguage
            if positional.count == 3, positional[1] == "--recording-language" {
                language = try recordingLanguage([positional[2]]) ?? .german
            } else {
                try require(positional, count: 1)
                language = RecordingLanguagePreference.value
            }
            let session = try await Authentication().session(upn: account)
            guard Person.isAddress(session.username),
                  session.username.caseInsensitiveCompare(positional[0]) == .orderedSame else {
                throw MeetingError.message("The smoke-test address must match the signed-in account.")
            }
            let organizer = Person(name: session.username, email: session.username)
            let result = try await session.service.smokeTest(organizer: organizer, recordingLanguage: language)
            try output(SmokeOutput(verified: result.recordAutomatically, deleted: true,
                                   recordingLanguage: result.recordingLanguage))
        default: throw MeetingError.message(help)
        }
    }

    static func accountOption(_ values: [String]) throws -> ([String], String?) {
        guard let index = values.firstIndex(of: "--account") else { return (values, nil) }
        let valueIndex = index + 1
        guard values.indices.contains(valueIndex), Person.isAddress(values[valueIndex]),
              !values[valueIndex].hasPrefix("--"), !values.dropFirst(valueIndex + 1).contains("--account") else {
            throw MeetingError.message("Use --account once with a Microsoft 365 username.")
        }
        var rest = values
        rest.removeSubrange(index...valueIndex)
        return (rest, values[valueIndex])
    }

    static func require(_ values: [String], count: Int) throws {
        guard values.count == count else { throw MeetingError.message(help) }
    }

    static func parseCreate(_ args: [String]) throws -> CreateInput {
        guard args.count.isMultiple(of: 2) else { throw MeetingError.message(help) }
        var values: [String: [String]] = [:]
        for index in stride(from: 0, to: args.count, by: 2) {
            let option = args[index]
            guard ["--sentence", "--title", "--duration", "--start", "--attendee", "--preset", "--record-automatically", "--recording-language", "--record-video", "--record-transcript"].contains(option),
                  !args[index + 1].hasPrefix("--") else {
                throw MeetingError.message(help)
            }
            values[option, default: []].append(args[index + 1])
        }
        let sentences = values["--sentence"] ?? []
        let titles = values["--title"] ?? []
        let starts = values["--start"] ?? []
        let minutes: Int?
        if sentences.isEmpty {
            guard titles.count == 1, starts.count == 1 else { throw MeetingError.message(help) }
            let duration = values["--duration"] ?? ["30"]
            guard duration.count == 1, let value = Int(duration[0]), (1...1440).contains(value) else {
                throw MeetingError.message("Duration must be a whole number between 1 and 1,440 minutes.")
            }
            minutes = value
        } else {
            guard sentences.count == 1, titles.isEmpty, starts.isEmpty,
                  values["--duration"] == nil, values["--attendee"] == nil, values["--preset"] == nil else {
                throw MeetingError.message(help)
            }
            minutes = nil
        }
        return CreateInput(title: titles.first, start: starts.first, sentence: sentences.first, duration: minutes,
                           attendees: values["--attendee"], presets: values["--preset"],
                           recordAutomatically: try recordingFlag("--record-automatically", in: values),
                           recordingLanguage: try recordingLanguage(values["--recording-language"]),
                           recordVideo: try recordingFlag("--record-video", in: values),
                           recordTranscript: try recordingFlag("--record-transcript", in: values))
    }

    private static func recordingLanguage(_ values: [String]?) throws -> RecordingLanguage? {
        guard let values else { return nil }
        guard values.count == 1, let language = RecordingLanguage(languageTag: values[0]) else {
            throw MeetingError.message("Use --recording-language once with a supported Teams language tag, e.g. de-DE or en-GB.")
        }
        return language
    }

    private static func recordingFlag(_ flag: String, in values: [String: [String]]) throws -> Bool? {
        guard let arguments = values[flag] else { return nil }
        guard arguments.count == 1, let value = arguments.first.flatMap(Bool.init) else {
            throw MeetingError.message("Use \(flag) once with true or false.")
        }
        return value
    }

    static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func output<T: Encodable>(_ value: T) throws {
        print(String(decoding: try json(value), as: UTF8.self))
    }

    private struct SmokeOutput: Encodable {
        let verified: Bool
        let deleted: Bool
        let recordingLanguage: RecordingLanguage?
    }
}
