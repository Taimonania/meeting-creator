import Foundation

public struct ClaudeLogin: Sendable, Decodable {
    public let loggedIn: Bool
    public let authMethod: String?
    public let apiProvider: String?
    public let email: String?
    public var usesSubscription: Bool { loggedIn && authMethod == "claude.ai" && apiProvider == "firstParty" }
}

public enum SentenceRecognition {
    public static func findClaude() async -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [home.appending(path: ".local/bin/claude").path, "/opt/homebrew/bin/claude",
                     "/usr/local/bin/claude", home.appending(path: ".claude/local/claude").path]
        if let result = try? await SentenceProcess.run(URL(filePath: "/bin/zsh"),
                                                       arguments: ["-lc", "command -v claude"], timeout: .seconds(2)),
           let path = String(data: result, encoding: .utf8)?.split(whereSeparator: \.isNewline).last,
           path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: String(path)) {
            return URL(filePath: String(path))
        }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    public static func login(_ executable: URL) async -> ClaudeLogin? {
        guard let data = try? await SentenceProcess.run(executable, arguments: ["auth", "status", "--json"],
                                                        timeout: .seconds(3), exitCodes: [0, 1]) else { return nil }
        return try? JSONDecoder().decode(ClaudeLogin.self, from: data)
    }
}

public enum RecognitionPhase: String, Sendable {
    case waiting, running, done, failed, skipped
}

public struct RecognitionProgress: Equatable, Sendable {
    public var quick: RecognitionPhase = .waiting
    public var detailed: RecognitionPhase = .waiting

    public init() {}

    public var canSend: Bool { detailed == .done || (detailed == .failed && quick == .done) }
}

public enum RecognitionEvent: Sendable {
    case phase(quick: Bool, RecognitionPhase)
    case preview(RecognizedMeeting)
    case final(RecognizedMeeting, apple: Bool)
}

public struct RecognitionPipeline: Sendable {
    public typealias Analyze = @Sendable () async throws -> RecognizedMeeting

    public static func run(quick: Analyze?, detailed: Analyze?, apple: Analyze?,
                           emit: @MainActor @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        if quick != nil { try await emit(.phase(quick: true, .running)) }
        else { try await emit(.phase(quick: true, .skipped)) }
        let final = detailed ?? apple
        try await emit(.phase(quick: false, final == nil ? .failed : .running))

        // Detailed results supersede a preview, even if the quick request has not returned yet.
        var previewReady = false
        var finalReady = false
        try await withThrowingTaskGroup(of: (Bool, Result<RecognizedMeeting, any Error>).self) { group in
            if let quick {
                group.addTask { await (true, capture(quick)) }
            }
            if let final {
                group.addTask { await (false, capture(final)) }
            }
            for try await (isQuick, result) in group {
                try Task.checkCancellation()
                switch result {
                case .success(let meeting):
                    do {
                        try await emit(isQuick ? .preview(meeting) : .final(meeting, apple: detailed == nil))
                        try await emit(.phase(quick: isQuick, .done))
                        if isQuick {
                            previewReady = true
                        } else {
                            finalReady = true
                            group.cancelAll()
                            return
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { try await emit(.phase(quick: isQuick, .failed)) }
                case .failure:
                    try await emit(.phase(quick: isQuick, .failed))
                }
            }
        }
        if detailed != nil, let apple, !previewReady, !finalReady {
            try Task.checkCancellation()
            try await emit(.phase(quick: false, .running))
            do {
                try await emit(.final(apple(), apple: true))
                try await emit(.phase(quick: false, .done))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await emit(.phase(quick: false, .failed))
            }
        }
    }

    private static func capture(_ analyze: Analyze) async -> Result<RecognizedMeeting, any Error> {
        do { return .success(try await analyze()) }
        catch { return .failure(error) }
    }
}
