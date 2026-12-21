import Foundation

public struct GraphRequest: Sendable {
    public var method = "GET"
    public var path: [String]
    public var query: [URLQueryItem] = []
    public var headers: [String: String] = [:]
    public var body: Data?

    public init(_ path: [String]) { self.path = path }

    public func url() throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "graph.microsoft.com"
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        components.percentEncodedPath = "/v1.0/" + path.map {
            $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }.joined(separator: "/")
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw MeetingError.message("Invalid Graph URL.") }
        return url
    }
}

public struct GraphFailure: LocalizedError, Sendable {
    public let status: Int
    public let code: String?
    public let requestID: String?

    public var errorDescription: String? {
        "Microsoft Graph returned HTTP \(status)" +
        (code.map { " (\($0))" } ?? "") + (requestID.map { ", request \($0)" } ?? "") + "."
    }
}

public struct GraphHTTP: Sendable {
    private let token: String
    private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(token: String, load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
        try await URLSession.shared.data(for: $0)
    }) {
        self.token = token
        self.load = load
    }

    public func send(_ input: GraphRequest) async throws -> Data {
        var request = try URLRequest(url: input.url(), timeoutInterval: 30)
        request.httpMethod = input.method
        request.httpBody = input.body
        if input.body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (field, value) in input.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        for attempt in 0...2 {
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse else {
                throw MeetingError.message("Graph returned an invalid response.")
            }
            if (200...299).contains(http.statusCode) { return data }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? (1 << attempt)
            if http.statusCode == 429, attempt < 2, (0...60).contains(retryAfter) {
                try await Task.sleep(for: .seconds(retryAfter))
                continue
            }
            let payload = try? JSONDecoder().decode(ErrorPayload.self, from: data)
            throw GraphFailure(status: http.statusCode, code: payload?.error.code,
                               requestID: http.value(forHTTPHeaderField: "request-id"))
        }
        throw MeetingError.message("Graph throttled the request.")
    }

    private struct ErrorPayload: Decodable {
        struct Detail: Decodable { let code: String }
        let error: Detail
    }
}

public struct CalendarBusyTime: Sendable {
    public let interval: DateInterval
    public let title: String

    public init(interval: DateInterval, title: String) {
        self.interval = interval
        self.title = title
    }
}

public struct MeetingService: Sendable {
    public typealias Transport = @Sendable (GraphRequest) async throws -> Data
    private let send: Transport
    private let now: @Sendable () -> Date
    private let pause: @Sendable (Duration) async throws -> Void

    public init(send: @escaping Transport, now: @escaping @Sendable () -> Date = { .now },
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.send = send
        self.now = now
        self.pause = pause
    }

    public func search(_ input: String) async throws -> [Person] {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let escaped = term.replacingOccurrences(of: "'", with: "''")
        var request = GraphRequest(["users"])
        request.query = [
            .init(name: "$select", value: "displayName,mail,userPrincipalName"),
            .init(name: "$filter", value: ["displayName", "givenName", "surname", "mail", "userPrincipalName"]
                .map { "startswith(\($0),'\(escaped)')" }.joined(separator: " or ")),
            .init(name: "$top", value: "50"),
        ]
        let response: Page<DirectoryUser> = try await decode(request)
        return Preset.unique(response.value.compactMap(\.person))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func searchNameParts(_ terms: [String]) async throws -> [Person] {
        var people: [Person] = []
        for offset in stride(from: 0, to: terms.count, by: 8) {
            let filters = terms[offset..<min(offset + 8, terms.count)].flatMap { term -> [String] in
                let value = term.replacingOccurrences(of: "'", with: "''")
                return ["givenName", "surname", "displayName", "mail", "userPrincipalName"]
                    .map { "\($0) eq '\(value)'" }
            }
            var request = GraphRequest(["users"])
            request.query = [
                .init(name: "$select", value: "displayName,mail,userPrincipalName"),
                .init(name: "$filter", value: filters.joined(separator: " or ")),
                .init(name: "$top", value: "999"),
            ]
            var visited = Set<URL>()
            while true {
                let page: Page<DirectoryUser> = try await decode(request)
                people += page.value.compactMap(\.person)
                guard let next = page.next else { break }
                guard next.scheme == "https", next.host == "graph.microsoft.com", next.path == "/v1.0/users",
                      visited.insert(next).inserted,
                      let query = URLComponents(url: next, resolvingAgainstBaseURL: false)?.queryItems else {
                    throw MeetingError.message("Microsoft Graph returned an invalid people page.")
                }
                request.query = query
            }
        }
        return Preset.unique(people)
    }

    public func busyTimes(in week: DateInterval) async throws -> [CalendarBusyTime] {
        let format = ISO8601DateFormatter()
        var request = GraphRequest(["me", "calendarView"])
        request.query = [
            .init(name: "startDateTime", value: format.string(from: week.start)),
            .init(name: "endDateTime", value: format.string(from: week.end)),
            .init(name: "$select", value: "start,end,showAs,isCancelled,subject,sensitivity"),
            .init(name: "$top", value: "100"),
        ]
        request.headers = ["Prefer": "outlook.timezone=\"UTC\""]
        var ranges: [CalendarBusyTime] = []
        var visited = Set<URL>()
        while true {
            let page: Page<CalendarBlock> = try await decode(request)
            for block in page.value where block.showAs != "free" && block.isCancelled != true {
                guard let start = block.start.date, let end = block.end.date, end > start else {
                    throw MeetingError.message("Microsoft Graph returned an invalid calendar interval.")
                }
                let subject = block.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hidden = ["private", "personal", "confidential"].contains(block.sensitivity ?? "")
                let title = hidden ? "Privater Termin" : subject.isEmpty ? "Termin" : subject
                ranges.append(CalendarBusyTime(interval: DateInterval(start: start, end: end), title: title))
            }
            guard let next = page.next else { return ranges }
            guard next.scheme == "https", next.host == "graph.microsoft.com",
                  next.path == "/v1.0/me/calendarView", visited.insert(next).inserted,
                  let query = URLComponents(url: next, resolvingAgainstBaseURL: false)?.queryItems else {
                throw MeetingError.message("Microsoft Graph returned an invalid calendar page.")
            }
            request.query = query
        }
    }

    public func resolve(_ terms: [String], search: (@Sendable (String) async throws -> [Person])? = nil) async throws -> [Person] {
        let lookup = search ?? self.search
        var people: [Person] = []
        for term in terms {
            let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
            if Person.isAddress(value) {
                people.append(Person(name: value, email: value))
                continue
            }
            let candidates = try await lookup(value)
            let exact = candidates.filter { $0.name.caseInsensitiveCompare(value) == .orderedSame }
            let matches = exact.isEmpty ? candidates : exact
            guard matches.count == 1, let person = matches.first else {
                let choices = matches.prefix(6).map { "\($0.name) <\($0.email)>" }.joined(separator: ", ")
                throw MeetingError.message(choices.isEmpty ? "No directory match for “\(value)”." :
                    "“\(value)” is ambiguous. Use an email address. Matches: \(choices).")
            }
            people.append(person)
        }
        return Preset.unique(people)
    }

    public func create(_ draft: MeetingDraft) async throws -> CreatedMeeting {
        let event = try await postEvent(draft)
        return try await completeRecording(for: event, mode: draft.recordingMode, language: draft.recordingLanguage)
    }

    public func retryRecording(_ pending: RecordingPending) async throws -> CreatedMeeting {
        let event = try await calendarEvent(pending.eventID)
        guard let start = event.start?.date, start > now() else {
            throw MeetingError.message("Choose a meeting that has not started.")
        }
        return try await completeRecording(for: event, mode: pending.recordingMode, language: pending.recordingLanguage)
    }

    public func smokeTest(organizer: Person, recordingLanguage: RecordingLanguage = .german) async throws -> CreatedMeeting {
        let draft = MeetingDraft(title: "MeetingCreator verification – delete after test",
                                 start: now().addingTimeInterval(7_200), duration: 10, people: [organizer],
                                 recordingLanguage: recordingLanguage)
        let event = try await postEvent(draft)
        let result: Result<CreatedMeeting, Error>
        do { result = .success(try await completeRecording(for: event, mode: draft.recordingMode, language: draft.recordingLanguage)) }
        catch { result = .failure(error) }
        do {
            var request = GraphRequest(["me", "events", event.id])
            request.method = "DELETE"
            _ = try await send(request)
        } catch {
            throw MeetingError.message("Test cleanup failed for event \(event.id). Delete that event in Outlook. \(error.localizedDescription)")
        }
        return try result.get()
    }

    private func postEvent(_ draft: MeetingDraft) async throws -> Event {
        guard !draft.title.isEmpty, draft.start > now(), (1...1440).contains(draft.duration),
              draft.people.allSatisfy({ Person.isAddress($0.email) }) else {
            throw MeetingError.message("Enter a title, a future start, a duration of 1–1,440 minutes and valid attendee addresses.")
        }
        let body = NewEvent(subject: draft.title, start: GraphTime(draft.start),
                            end: GraphTime(draft.start.addingTimeInterval(Double(draft.duration) * 60)),
                            attendees: draft.people.map { NewEvent.Attendee(emailAddress: .init(address: $0.email, name: $0.name)) })
        var request = GraphRequest(["me", "events"])
        request.method = "POST"
        request.headers = ["Prefer": "IdType=\"ImmutableId\""]
        request.body = try JSONEncoder().encode(body)
        return try await decode(request)
    }

    private func calendarEvent(_ id: String) async throws -> Event {
        var request = GraphRequest(["me", "events", id])
        request.headers = ["Prefer": "outlook.timezone=\"UTC\", IdType=\"ImmutableId\""]
        return try await decode(request)
    }

    private func completeRecording(for event: Event, mode: RecordingMode,
                                   language: RecordingLanguage) async throws -> CreatedMeeting {
        let settings = RecordingSettings(mode: mode, language: language)
        var url = event.onlineMeeting?.joinUrl
        do {
            for delay in [0, 1, 2, 4, 8] {
                if delay > 0 { try await pause(.seconds(delay)) }
                if url == nil { url = try await calendarEvent(event.id).onlineMeeting?.joinUrl }
                guard let url, let online = try await onlineMeeting(joinURL: url) else { continue }
                if !online.matches(settings) {
                    if let start = event.start?.date, start <= now() {
                        throw MeetingError.message("The meeting has already started.")
                    }
                    var patch = GraphRequest(["me", "onlineMeetings", online.id])
                    patch.method = "PATCH"
                    patch.body = try JSONEncoder().encode(settings)
                    _ = try await send(patch)
                }
                let confirmed: OnlineMeeting = try await decode(GraphRequest(["me", "onlineMeetings", online.id]))
                guard confirmed.matches(settings) else {
                    throw MeetingError.message("Graph did not confirm the requested recording settings.")
                }
                return CreatedMeeting(eventID: event.id, joinURL: url,
                                      recordAutomatically: settings.recordAutomatically, recordingMode: mode,
                                      recordingLanguage: language)
            }
            throw MeetingError.message("Teams has not returned meeting options for the calendar event.")
        } catch {
            throw RecordingPending(eventID: event.id, joinURL: url,
                                   reason: error.localizedDescription, recordingMode: mode, recordingLanguage: language)
        }
    }

    private func onlineMeeting(joinURL: URL) async throws -> OnlineMeeting? {
        var request = GraphRequest(["me", "onlineMeetings"])
        let escaped = joinURL.absoluteString.replacingOccurrences(of: "'", with: "''")
        request.query = [.init(name: "$filter", value: "JoinWebUrl eq '\(escaped)'")]
        let page: Page<OnlineMeeting> = try await decode(request)
        guard page.value.count <= 1, page.next == nil else {
            throw MeetingError.message("Graph returned more than one Teams meeting for the join URL.")
        }
        return page.value.first
    }

    private func decode<T: Decodable>(_ request: GraphRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: await send(request))
    }
}

private struct Page<T: Decodable>: Decodable {
    let value: [T]
    let next: URL?

    enum CodingKeys: String, CodingKey {
        case value
        case next = "@odata.nextLink"
    }
}

private struct DirectoryUser: Decodable {
    var displayName: String?
    var mail: String?
    var userPrincipalName: String?

    var person: Person? {
        guard let address = mail ?? userPrincipalName, Person.isAddress(address),
              !address.localizedCaseInsensitiveContains("#EXT#") else { return nil }
        return Person(name: displayName ?? address, email: address)
    }
}

private struct CalendarBlock: Decodable {
    let subject: String?
    let sensitivity: String?
    let start: GraphTime
    let end: GraphTime
    let showAs: String?
    let isCancelled: Bool?
}

private struct Event: Decodable {
    struct Link: Decodable { let joinUrl: URL? }
    var id: String
    var start: GraphTime?
    var onlineMeeting: Link?
}

private struct RecordingSettings: Encodable {
    let recordAutomatically: Bool
    let allowRecording = true
    let allowTranscription = true
    let meetingSpokenLanguageTag: String

    init(mode: RecordingMode, language: RecordingLanguage) {
        recordAutomatically = mode != .off
        meetingSpokenLanguageTag = language.rawValue
    }
}

private struct OnlineMeeting: Decodable {
    var id: String
    var recordAutomatically: Bool?
    var allowRecording: Bool?
    var allowTranscription: Bool?
    var meetingSpokenLanguageTag: String?

    func matches(_ settings: RecordingSettings) -> Bool {
        recordAutomatically == settings.recordAutomatically &&
            allowRecording == settings.allowRecording &&
            allowTranscription == settings.allowTranscription &&
            meetingSpokenLanguageTag?.caseInsensitiveCompare(settings.meetingSpokenLanguageTag) == .orderedSame
    }
}

private struct GraphTime: Codable {
    let dateTime: String
    let timeZone: String

    init(_ date: Date) {
        dateTime = String(ISO8601DateFormatter().string(from: date).dropLast())
        timeZone = "UTC"
    }

    var date: Date? {
        // Requests explicitly select UTC, Graph returns local dateTime without an offset.
        guard ["UTC", "Etc/UTC"].contains(timeZone) else { return nil }
        return MeetingTime.wireDate(dateTime) ?? MeetingTime.wireDate(dateTime + "Z")
    }
}

private struct NewEvent: Encodable {
    struct Attendee: Encodable {
        struct Address: Encodable {
            let address: String
            let name: String
        }
        let type = "required"
        let emailAddress: Address
    }

    let subject: String
    let start: GraphTime
    let end: GraphTime
    let attendees: [Attendee]
    let isOnlineMeeting = true
    let onlineMeetingProvider = "teamsForBusiness"
    let transactionId = UUID().uuidString
}
