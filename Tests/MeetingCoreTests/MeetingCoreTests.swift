import Foundation
import MeetingCore

private let now = Date(timeIntervalSince1970: 1_798_000_000)

private func parsesLocalTimeAndRejectsMissingHour() throws {
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = try required(TimeZone(identifier: "Europe/Berlin"))
    let anchor = try required(ISO8601DateFormatter().date(from: "2027-03-27T10:00:00Z"))
    let expected = try required(ISO8601DateFormatter().date(from: "2027-03-27T12:30:00Z"))
    try expect(try MeetingTime.parse("13:30", now: anchor, calendar: berlin) == expected)
    try expect(try MeetingTime.parse("2027-03-27T13:30:00+01:00", now: anchor, calendar: berlin) == expected)
    try expectMeetingError { try MeetingTime.parse("morgen 02:15", now: anchor, calendar: berlin) }
    try expectMeetingError { try MeetingTime.parse("09:00", now: anchor, calendar: berlin) }
    try expectMeetingError { try MeetingTime.parse("2027-02-31 13:30", now: anchor, calendar: berlin) }
}

private func resolvesMultiplePresetsCaseInsensitivelyAndDeduplicates() throws {
    let a = Person(name: "Alice", email: "Alice@example.org")
    let b = Person(name: "Bob", email: "bob@example.org")
    let alias = Person(name: "Alice Alias", email: "alice@example.org")
    let presets = [try Preset(name: "Team Alle", people: [a]),
                   try Preset(name: "All", people: [alias, b])]
    try expect(try Preset.resolve(["team alle", "ALL"], in: presets) == [a, b])
    try expectMeetingError { try Preset.resolve(["missing"], in: presets) }
}

private func attendeeSelectionKeepsOverlappingSourcesUntilTheyAreRemoved() throws {
    let a = Person(name: "Alice", email: "Alice@example.org")
    let b = Person(name: "Bob", email: "bob@example.org")
    let c = Person(name: "Charlie", email: "charlie@example.org")
    let alias = Person(name: "Alice Alias", email: "alice@example.org")
    let team = try Preset(name: "Team", people: [alias, b])
    let another = try Preset(name: "Another team", people: [b, c])

    var selection = PeopleSelection()
    selection.add(.person(a))
    selection.add(.person(alias))
    selection.add(.preset(team))
    selection.add(.preset(team))
    selection.add(.preset(another))
    try expect(selection.chips.map(\.id) == [.person(a.id), .preset(team.id), .preset(another.id)])
    try expect(selection.people == [a, b, c])

    selection.remove(.preset(team))
    try expect(selection.people == [a, b, c])
    try expect(selection.removeLast())
    try expect(selection.people == [a])

    selection.add(.preset(team))
    selection.remove(.person(alias))
    try expect(selection.people == [alias, b])
    try expect(selection.removeLast())
    try expect(selection.people.isEmpty)
    try expect(!selection.removeLast())
}

private func formatsAttendeeSummary() throws {
    let mira = Person(name: "  Mira   Stein  ", email: "mira@example.invalid")
    let nuri = Person(name: "Nuri Yılmaz", email: "nuri@example.invalid")
    let sam = Person(name: "Sam", email: "sam@example.invalid")
    let pat = Person(name: "", email: "pat.reed@example.invalid")
    let lou = Person(name: "lou@example.invalid", email: "lou@example.invalid")
    let excluded = Person(name: "Jona Hahn", email: "jona@example.invalid")
    let direct = AttendeeSummary(PeopleSelection([mira, nuri, sam, pat, lou]))
    try expect(direct.fullText == "Mira\u{00A0}S, Nuri\u{00A0}Y, Sam, pat.reed, lou")
    try expect(direct.fitting { $0.count <= 18 } == "Mira\u{00A0}S, Nuri\u{00A0}Y, +3")
    try expect(direct.fitting { $0.count <= 4 } == "+5")

    let team = try Preset(name: "Team Alle", people: [mira, nuri, sam, excluded])
    let studio = try Preset(name: "Studio", people: [mira, pat])
    var selection = PeopleSelection([mira, lou])
    selection.add(.preset(team))
    selection.setExcluded(excluded, true)
    try expect(AttendeeSummary(selection).fullText == "Team Alle (3), lou")

    selection.add(.preset(studio))
    let groups = AttendeeSummary(selection)
    try expect(groups.fullText == "Team Alle (3), Studio (2), lou")
    try expect(groups.fitting { $0.count <= 19 } == "Team Alle (3), +2")
    try expect(groups.fitting { $0.count <= 4 } == "+5")

    var allExcluded = PeopleSelection([mira])
    let emptyGroup = try Preset(name: "Studio", people: [excluded])
    allExcluded.add(.preset(emptyGroup))
    allExcluded.setExcluded(excluded, true)
    try expect(AttendeeSummary(allExcluded).fullText == "Mira\u{00A0}S")
    try expect(AttendeeSummary(PeopleSelection()).fullText.isEmpty)
}

private func removesLegacyDismissalsWithoutChangingPresets() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let files = FileManager.default
    defer { try? files.removeItem(at: base) }
    try LocalStore.removeLegacyDismissals(base: base)
    try expect(!files.fileExists(atPath: base.path))

    let store = LocalStore(account: "test", base: base)
    try store.savePreset(Preset(name: "Keep", people: [.init(name: "Alice", email: "a@example.org")]))
    let account = try required(files.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).first)
    let legacy = account.appending(path: "dismissals.json")
    let unrelated = base.appending(path: "dismissals.json")
    try Data("{}".utf8).write(to: legacy)
    try Data("{}".utf8).write(to: unrelated)
    try LocalStore.removeLegacyDismissals(base: base)
    try LocalStore.removeLegacyDismissals(base: base)
    try expect(!files.fileExists(atPath: legacy.path))
    try expect(files.fileExists(atPath: unrelated.path))
    try expect(try store.presets().map(\.name) == ["Keep"])
}

private func searchesDirectoryUsingEscapedPrefixFilters() async throws {
    let fake = FakeGraph([
        #"{"value":[{"displayName":"O'Neil","mail":null,"userPrincipalName":"one@example.org"},{"displayName":"Duplicate","mail":"ONE@example.org"},{"displayName":"No address"}]}"#,
    ])
    let service = MeetingService(send: { try await fake.send($0) })
    try expect(try await service.search("  ") == [])
    try expect(try await service.search("  O'Ne  ") == [Person(name: "O'Neil", email: "one@example.org")])
    let requests = await fake.requests
    try expect(requests.count == 1)
    let request = try required(requests.first)
    try expect(request.path == ["users"])
    let url = try required(URLComponents(url: request.url(), resolvingAgainstBaseURL: false))
    let query = try required(url.queryItems)
    try expect(query.first { $0.name == "$select" }?.value == "displayName,mail,userPrincipalName")
    try expect(query.first { $0.name == "$filter" }?.value ==
        "startswith(displayName,'O''Ne') or startswith(givenName,'O''Ne') or startswith(surname,'O''Ne') or startswith(mail,'O''Ne') or startswith(userPrincipalName,'O''Ne')")
}

private func searchesNamePartsWithExactFiltersAndPagination() async throws {
    let fake = FakeGraph([
        #"{"value":[{"displayName":"Mira Stein","mail":"mira@example.invalid"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/users?$skiptoken=next"}"#,
        #"{"value":[{"displayName":"A. O'Neil","mail":"oneil@example.invalid"}]}"#,
    ])
    let service = MeetingService(send: { try await fake.send($0) })
    let matches = try await service.searchNameParts(["Mira", "O'Neil"])
    try expect(matches.map(\.id) == ["mira@example.invalid", "oneil@example.invalid"])
    let requests = await fake.requests
    try expect(requests[0].query.first { $0.name == "$filter" }?.value?.contains("surname eq 'O''Neil'") == true)
    try expect(requests[1].query == [.init(name: "$skiptoken", value: "next")])
}

private func rejectsPresetNameCollisionsWithoutOverwriting() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = LocalStore(account: "presets", base: base)
    let alice = Person(name: "Alice", email: "alice@example.org")
    let bob = Person(name: "Bob", email: "bob@example.org")
    let first = try Preset(name: "Kernteam", people: [alice])
    let second = try Preset(name: "Studio", people: [bob])
    try store.savePreset(first)
    try store.savePreset(second)

    let duplicate = try Preset(name: "  KERNTEAM ", people: [bob])
    for id in [nil, second.id] {
        do {
            try store.savePreset(duplicate, replacing: id)
            throw TestFailure("Preset collision should have failed")
        } catch let error as MeetingError {
            try expect(error.errorDescription == "„KERNTEAM“ gibt es schon")
        }
        let stored = try store.presets()
        try expect(stored.map(\.name) == [first.name, second.name])
        try expect(stored.flatMap(\.people) == [alice, bob])
    }

    try store.savePreset(duplicate, replacing: first.id)
    try expect(try store.presets().map(\.name) == [duplicate.name, second.name])
    let renamed = try Preset(name: "Kundenrunde", people: [bob])
    try store.savePreset(renamed, replacing: first.id)
    let stored = try store.presets()
    try expect(stored.map(\.name) == [renamed.name, second.name])
    try expect(stored.flatMap(\.people) == [bob, bob])
}

private func persistsPresetEditsAndDeletesForTheSameAccount() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let people = [Person(name: "Test", email: "test@example.org")]
    let original = try Preset(name: "Original", people: people)
    let edited = try Preset(name: "Renamed", people: people)
    let store = LocalStore(account: "test", base: base)
    try expect(try store.presets().isEmpty)
    try store.savePreset(original)
    let reopened = LocalStore(account: "test", base: base)
    try expect(try reopened.presets().map(\.name) == ["Original"])
    try expect(try LocalStore(account: "other", base: base).presets().isEmpty)
    try reopened.savePreset(edited, replacing: original.id)
    try expect(try store.presets().map(\.name) == ["Renamed"])
    try expect(try Preset.resolve(["renamed"], in: store.presets()) == people)
    try store.deletePreset(edited.id)
    try expect(try reopened.presets().isEmpty)
}

private func createsTeamsEventAndConfirmsRecording() async throws {
    let fake = FakeGraph([
        event, #"{"value":[]}"#, onlineOff, #"{}"#, onlineOn,
    ])
    let service = MeetingService(send: { try await fake.send($0) }, now: { now }, pause: { _ in })
    let draft = MeetingDraft(title: "Test", start: now.addingTimeInterval(3600), duration: 30,
                             people: [.init(name: "Timo", email: "timo@example.org")])
    let created = try await service.create(draft)
    try expect(created.recordAutomatically)
    try expect(created.eventID == "event-1")
    let requests = await fake.requests
    try expect(requests.map(\.method) == ["POST", "GET", "GET", "PATCH", "GET"])
    try expect(requests[0].path == ["me", "events"])
    let body = try required(requests[0].body)
    let posted = try required(JSONSerialization.jsonObject(with: body) as? [String: Any])
    try expect(posted["onlineMeetingProvider"] as? String == "teamsForBusiness")
    try expect(posted["isOnlineMeeting"] as? Bool == true)
    try expect(posted["transactionId"] as? String != nil)
    try expect((posted["attendees"] as? [[String: Any]])?.count == 1)
    try expect(requests[1].query.first?.value == "JoinWebUrl eq 'https://teams.microsoft.com/l/meetup-join/test%2Fvalue?x=a+b&y=2'")
    try expect(try requests[1].url().absoluteString.contains("test%252Fvalue?x%3Da%2Bb%26y%3D2"))
    try expect(requests[3].path == ["me", "onlineMeetings", "online/id"])
    try expect(try requests[3].url().absoluteString.hasSuffix("online%2Fid"))
    let settings = try required(JSONSerialization.jsonObject(with: required(requests[3].body)) as? [String: Any])
    try expect(settings["recordAutomatically"] as? Bool == true)
    try expect(settings["allowRecording"] as? Bool == true)
    try expect(settings["allowTranscription"] as? Bool == true)
    try expect(settings["meetingSpokenLanguageTag"] as? String == "de-DE")
    try expect(created.recordingLanguage == .german)
    try expect(created.recordingMode == .videoAndTranscript)
    try expect(requests[4].path == requests[3].path)
}

private func mapsRecordingModesAndChecksGraphReadBack() async throws {
    try expect(RecordingMode(automatic: nil) == .videoAndTranscript)
    try expect(RecordingMode(automatic: false, legacyVideo: true, legacyTranscript: true) == .off)
    try expect(RecordingMode(automatic: true, legacyVideo: false, legacyTranscript: false) == .videoAndTranscript)
    try expect(RecordingMode(automatic: nil, legacyVideo: true, legacyTranscript: false) == .off)
    try expect(RecordingMode(automatic: nil, legacyVideo: false, legacyTranscript: true) == .off)
    try expect(RecordingMode(automatic: nil, legacyVideo: true, legacyTranscript: true) == .videoAndTranscript)

    let initiallyOn = #"{"value":[{"id":"online/id","recordAutomatically":true,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}]}"#
    for (mode, initial, confirmed, expectedPatch) in [
        (RecordingMode.off, initiallyOn,
         #"{"id":"online/id","recordAutomatically":false,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}"#,
         ["recordAutomatically": false, "allowRecording": true, "allowTranscription": true]),
    ] {
        let fake = FakeGraph([event, initial, #"{}"#, confirmed])
        let service = MeetingService(send: { try await fake.send($0) }, now: { now })
        let draft = MeetingDraft(title: "Test", start: now.addingTimeInterval(3600), duration: 30,
                                 people: [], recordingMode: mode)
        let result = try await service.create(draft)
        try expect(result.recordingMode == mode)
        try expect(result.recordAutomatically == (mode != .off))
        let requests = await fake.requests
        let patch = try required(JSONSerialization.jsonObject(with: required(requests[2].body)) as? [String: Any])
        try expect(requests.map(\.method) == ["POST", "GET", "PATCH", "GET"])
        try expect(expectedPatch.allSatisfy { patch[$0.key] as? Bool == $0.value })
        try expect(patch["meetingSpokenLanguageTag"] as? String == "de-DE")
    }

    let denied = #"{"id":"online/id","recordAutomatically":false,"allowRecording":true,"allowTranscription":false}"#
    let fake = FakeGraph([event, initiallyOn, #"{}"#, denied])
    let service = MeetingService(send: { try await fake.send($0) }, now: { now })
    let draft = MeetingDraft(title: "Test", start: now.addingTimeInterval(3600), duration: 30,
                             people: [], recordingMode: .off)
    do {
        _ = try await service.create(draft)
        throw TestFailure("Expected mismatched transcription settings to remain pending")
    } catch let pending as RecordingPending {
        try expect(pending.recordingMode == .off)
    }
}

private func keepsEventIDOnFailedConfirmationAndSmokeTestDeletes() async throws {
    let fake = FakeGraph([event, onlineOff, #"{}"#, #"{"id":"online/id","recordAutomatically":false}"#, ""])
    let service = MeetingService(send: { try await fake.send($0) }, now: { now }, pause: { _ in })
    do {
        _ = try await service.smokeTest(organizer: .init(name: "Timo", email: "timo@example.org"))
        throw TestFailure("Expected unconfirmed recording")
    } catch let pending as RecordingPending {
        try expect(pending.eventID == "event-1")
        try expect(pending.joinURL != nil)
    }
    let requests = await fake.requests
    try expect(requests.last?.method == "DELETE")
    try expect(requests.last?.path == ["me", "events", "event-1"])
}

private func retriesRecordingWithoutPostingAnotherEvent() async throws {
    let createdEvent = #"{"id":"event-1","start":{"dateTime":"2027-01-01T10:00:00","timeZone":"UTC"},"onlineMeeting":{"joinUrl":"https://teams.microsoft.com/example"}}"#
    let british = onlineOn.replacingOccurrences(of: "de-DE", with: "en-GB")
    let fake = FakeGraph([createdEvent, onlineOff, #"{}"#, onlineOn,
                          createdEvent, onlineOff, #"{}"#, british])
    let service = MeetingService(send: { try await fake.send($0) }, now: { now })
    let draft = MeetingDraft(title: "Test", start: now.addingTimeInterval(3600), duration: 30, people: [],
                             recordingLanguage: .britishEnglish)
    do {
        _ = try await service.create(draft)
        throw TestFailure("Expected unconfirmed recording")
    } catch let pending as RecordingPending {
        try expect(pending.recordingLanguage == .britishEnglish)
        let result = try await service.retryRecording(pending)
        try expect(result.recordAutomatically)
        try expect(result.recordingLanguage == .britishEnglish)
    }
    let requests = await fake.requests
    try expect(requests.map(\.method) == ["POST", "GET", "PATCH", "GET", "GET", "GET", "PATCH", "GET"])
    try expect(requests[4].path == ["me", "events", "event-1"])
    for request in requests.filter({ $0.method == "PATCH" }) {
        let patch = try required(JSONSerialization.jsonObject(with: required(request.body)) as? [String: Any])
        try expect(patch["meetingSpokenLanguageTag"] as? String == "en-GB")
    }
}

private let event = #"{"id":"event-1","onlineMeeting":{"joinUrl":"https://teams.microsoft.com/l/meetup-join/test%2Fvalue?x=a+b&y=2"}}"#
private let onlineOff = #"{"value":[{"id":"online/id","recordAutomatically":false,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}]}"#
private let onlineOn = #"{"id":"online/id","recordAutomatically":true,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}"#

private actor FakeGraph {
    var requests: [GraphRequest] = []
    private var replies: [Data]

    init(_ replies: [String]) {
        self.replies = replies.map { Data($0.utf8) }
    }

    func send(_ request: GraphRequest) throws -> Data {
        requests.append(request)
        guard !replies.isEmpty else { throw MeetingError.message("Unexpected Graph request") }
        return replies.removeFirst()
    }
}

private func recoversOnlyUnambiguousAccountsUnlessSignedOut() throws {
    let first = CachedAccountSelection(accountID: "one", tenantID: UUID())
    let otherAccount = CachedAccountSelection(accountID: "two", tenantID: first.tenantID)
    let otherTenant = CachedAccountSelection(accountID: "one", tenantID: UUID())
    try expect(CachedAccountSelection.recover([], disabled: false) == nil)
    try expect(CachedAccountSelection.recover([first], disabled: false) == first)
    try expect(CachedAccountSelection.recover([first, first], disabled: false) == first)
    try expect(CachedAccountSelection.recover([first, otherAccount], disabled: false) == nil)
    try expect(CachedAccountSelection.recover([first, otherTenant], disabled: false) == nil)
    try expect(CachedAccountSelection.recover([first], disabled: true) == nil)
}

private func migratesLegacyPresetsAndSettingsOnce() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appending(path: UUID().uuidString)
    let legacy = directory.appending(path: "Meeting Bar")
    let current = directory.appending(path: "MeetingCreator")
    defer { try? files.removeItem(at: directory) }

    let ann = Person(name: "Ann", email: "ann@example.org")
    let oldPreset = try Preset(name: "Legacy", people: [ann])
    let legacyStore = LocalStore(account: "timo", base: legacy)
    let store = LocalStore(account: "timo", base: current)
    try legacyStore.savePreset(oldPreset)
    try legacyStore.rememberInvitees([ann])
    let previousOther = LocalStore(account: "other", base: legacy)
    let currentOther = LocalStore(account: "other", base: current)
    let currentPreset = try Preset(name: "Already saved", people: [ann])
    try previousOther.savePreset(oldPreset)
    try currentOther.savePreset(currentPreset)
    let entra = Data("{}".utf8)
    try entra.write(to: legacy.appending(path: "Entra.json"))

    try LocalStore.migrateLegacyData(from: legacy, to: current)
    try expect(try store.presets().map(\.name) == [oldPreset.name])
    try expect(try store.recentInvitees() == [ann])
    try expect(try currentOther.presets().map(\.name) == [currentPreset.name])
    try expect(try Data(contentsOf: current.appending(path: "Entra.json")) == entra)
    try store.deletePreset(oldPreset.id)
    try LocalStore.migrateLegacyData(from: legacy, to: current)
    try expect(try store.presets().isEmpty)
    try expect(try legacyStore.presets().map(\.name) == [oldPreset.name])
}

@main
struct MeetingCoreChecks {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--recognition-speed" {
            try await recognitionSpeed(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--on-device-smoke"]) {
            try await onDeviceSmoke()
            return
        }
        try recoversOnlyUnambiguousAccountsUnlessSignedOut()
        try await multiAccountChecks()
        try sharedLocalStoreChecks()
        try parsesLocalTimeAndRejectsMissingHour()
        try resolvesMultiplePresetsCaseInsensitivelyAndDeduplicates()
        try attendeeSelectionKeepsOverlappingSourcesUntilTheyAreRemoved()
        try formatsAttendeeSummary()
        try removesLegacyDismissalsWithoutChangingPresets()
        try migratesLegacyPresetsAndSettingsOnce()
        try await createsTeamsEventAndConfirmsRecording()
        try await keepsEventIDOnFailedConfirmationAndSmokeTestDeletes()
        try await retriesRecordingWithoutPostingAnotherEvent()
        try await searchesDirectoryUsingEscapedPrefixFilters()
        try await searchesNamePartsWithExactFiltersAndPagination()
        try persistsPresetEditsAndDeletesForTheSameAccount()
        try rejectsPresetNameCollisionsWithoutOverwriting()
        try await mapsRecordingModesAndChecksGraphReadBack()
        try await calendarViewReadsBusyBlocksAcrossPages()
        let count = try await sentenceChecks()
        let providerCount = try await providerChecks()
        let timeCount = try invitationTimeChecks()
        let viewportCount = try timeBandViewportChecks()
        let gestureCount = try timeBandGestureChecks()
        let axisCount = try timeBandAxisChecks()
        print("18 Meeting Core checks, \(count) sentence cases, \(providerCount) provider cases, \(timeCount) invitation time cases, \(viewportCount) time band viewport cases, \(gestureCount) time band gesture cases, and \(axisCount) axis layouts passed.")
    }
}

private struct TestFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func expect(_ condition: Bool, line: Int = #line) throws {
    guard condition else { throw TestFailure("Expectation failed at line \(line).") }
}

private func required<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw TestFailure("Expected a value at line \(line).") }
    return value
}

private func expectMeetingError(_ work: () throws -> Any, line: Int = #line) throws {
    do { _ = try work() }
    catch is MeetingError { return }
    throw TestFailure("Expected a MeetingError at line \(line).")
}


private func calendarViewReadsBusyBlocksAcrossPages() async throws {
    let fake = FakeGraph([
        #"{"value":[{"start":{"dateTime":"2026-12-18T10:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-12-18T10:30:00","timeZone":"UTC"},"showAs":"busy","subject":"Kunde Weekly"},{"start":{"dateTime":"2026-12-18T11:00:00","timeZone":"UTC"},"end":{"dateTime":"2026-12-18T11:30:00","timeZone":"UTC"},"showAs":"free"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/calendarView?%24skiptoken=abc%2Bdef"}"#,
        #"{"value":[{"start":{"dateTime":"2026-12-18T12:00:00","timeZone":"UTC"},"end":{"dateTime":"2026-12-18T12:30:00","timeZone":"UTC"},"isCancelled":true},{"start":{"dateTime":"2026-12-18T13:00:00","timeZone":"UTC"},"end":{"dateTime":"2026-12-18T13:30:00","timeZone":"UTC"},"subject":"Private subject","sensitivity":"private"}]}"#,
    ])
    let service = MeetingService(send: { try await fake.send($0) })
    let start = try required(ISO8601DateFormatter().date(from: "2026-12-14T00:00:00Z"))
    let intervals = try await service.busyTimes(in: DateInterval(start: start, duration: 7 * 86400))
    try expect(intervals.map(\.title) == ["Kunde Weekly", "Privater Termin"])
    try expect(intervals.allSatisfy { $0.interval.duration == 1800 })
    let requests = await fake.requests
    try expect(requests.map(\.path) == [["me", "calendarView"], ["me", "calendarView"]])
    try expect(requests[0].query.first?.value == "2026-12-14T00:00:00Z")
    try expect(requests[0].query.first(where: { $0.name == "$select" })?.value?.contains("subject,sensitivity") == true)
    try expect(requests[1].query.first?.value == "abc+def")
}
