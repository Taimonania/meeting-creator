import Foundation
import MeetingCore

private let now = Date(timeIntervalSince1970: 1_798_448_400)
private let context = MeetingSentence(now: now, timeZone: TimeZone(identifier: "Europe/Berlin")!)

private func require(_ value: Bool, _ label: String) throws {
    guard value else { throw MeetingError.message("Recognition test failed: \(label)") }
}

private struct Invalid: Error {}

func sentenceChecks() async throws -> Int {
    let member = Person(name: "Mara", email: "mara@example.invalid")
    let excluded = Person(name: "Lio", email: "lio@example.invalid")
    let account = MeetingAccount(selection: CachedAccountSelection(accountID: "fixture-b", tenantID: UUID()),
                                 username: "host@example.invalid", organization: "Firma B")
    let preset = try Preset(name: "Team Alle", people: [member, excluded])
    let catalog = RecognitionCatalog(accounts: [account], presets: [preset], people: [member])
    let prompt = try catalog.prompt("Review mit Mara und Team Alle, ohne Lio, als Firma B", context: context)
    try require(prompt.contains("Firma B") && prompt.contains(member.email) && prompt.contains("Team Alle"),
                "prompt includes routing context")
    let timing = try catalog.schema(.schedule)
    let roles = try catalog.schema(.assignment)
    try require(timing.contains("description") && roles.contains("description"), "per-field explanations")
    let decoded = try JSONDecoder().decode(RecognitionCatalog.Assignment.self,
        from: Data(#"{"s":"Review","p":["p0"],"v":["v0"],"u":["Nela","Ivo"],"x":["p1"],"a":"a0","r":false}"#.utf8))
    let meeting = try catalog.recognize(.init(date: context.dayText(now), time: "16:30", duration: 45), decoded,
                                        input: "Review mit Team Alle, Mara, Nela und Ivo ohne Lio als Firma B", context: context)
    try require(meeting.account == account && meeting.knownPeople == [member], "ID routing")
    let searches = SearchProbe()
    let resolved = try await context.resolve(meeting.fields, presets: catalog.presets, knownPeople: meeting.knownPeople) { name in
        await searches.search(name)
    }
    try require(resolved.selection.people.map(\.name).sorted() == ["Ivo", "Mara", "Nela"], "preset exclusion and deduplication")
    let hits = await searches.maximum
    try require(hits == 2, "parallel directory lookup")
    for invalid in [RecognitionCatalog.Assignment(title: "x", account: "missing"),
                    .init(title: "x", people: ["missing"]), .init(title: "x", unknown: ["not in input"]),
                    .init(title: "x", exclusions: ["p1"])] {
        do {
            _ = try catalog.recognize(.init(time: "10:00"), invalid, input: "Review", context: context)
            throw Invalid()
        } catch is MeetingError {}
    }
    for bad in ["12:5", "24:00", "12:70", "xx:yy"] {
        do {
            _ = try catalog.recognize(.init(time: bad), .init(title: "Review"), input: "Review", context: context)
            throw Invalid()
        } catch is MeetingError {}
    }
    return 12
}

private actor SearchProbe {
    var running = 0
    var maximum = 0
    func search(_ term: String) async -> [Person] {
        running += 1
        maximum = max(running, maximum)
        try? await Task.sleep(for: .milliseconds(50))
        running -= 1
        return [Person(name: term, email: "\(term.lowercased())@example.invalid")]
    }
}

@MainActor
private final class ProgressProbe {
    var progress = RecognitionProgress()
    var titles: [String] = []
    var previewGate: Bool?
    func accept(_ event: RecognitionEvent) {
        switch event {
        case .preview(let meeting): titles.append(meeting.fields.title); previewGate = progress.canSend
        case .final(let meeting, _): titles.append(meeting.fields.title)
        case .phase(let quick, let phase):
            if quick { progress.quick = phase }
            else { progress.detailed = phase }
        }
    }
}

@MainActor
func providerChecks() async throws -> Int {
    @Sendable func result(_ title: String) -> RecognizedMeeting {
        var fields = SentenceFields()
        fields.title = title
        return .init(fields: fields)
    }
    let ordered = ProgressProbe()
    try await RecognitionPipeline.run(quick: { result("Preview") }, detailed: {
        try await Task.sleep(for: .milliseconds(35))
        return result("Final")
    }, apple: { throw Invalid() }, emit: ordered.accept)
    try require(ordered.titles == ["Preview", "Final"] && ordered.previewGate == false && ordered.progress.canSend,
                "preview never unlocks sending until detailed result")
    let failed = ProgressProbe()
    try await RecognitionPipeline.run(quick: { result("Preview") }, detailed: { throw Invalid() },
                                       apple: { result("Should not run") }, emit: failed.accept)
    try require(failed.titles == ["Preview"] && failed.progress.detailed == .failed && failed.progress.canSend,
                "Claude failure keeps usable preview and does not invoke Apple")
    let apple = ProgressProbe()
    try await RecognitionPipeline.run(quick: nil, detailed: nil, apple: { result("Apple") }, emit: apple.accept)
    try require(apple.titles == ["Apple"] && apple.progress.quick == .skipped && apple.progress.canSend, "Apple only when Claude is unavailable")
    let appleAfterFailure = ProgressProbe()
    try await RecognitionPipeline.run(quick: { throw Invalid() }, detailed: { throw Invalid() },
                                       apple: { result("Apple") }, emit: appleAfterFailure.accept)
    try require(appleAfterFailure.titles == ["Apple"] && appleAfterFailure.progress.canSend,
                "Apple can recover when Claude fails and no usable preview exists")
    let noDraft = ProgressProbe()
    try await RecognitionPipeline.run(quick: nil, detailed: { throw Invalid() }, apple: nil, emit: noDraft.accept)
    try require(!noDraft.progress.canSend, "both unavailable cannot send")
    try await processLifecycle()
    try await jevConnectionChecks()
    return 16
}

private func jevConnectionChecks() async throws {
    let cases: [(Int, String, String?)] = [
        (200, #"{"models":[{"name":"jev-latest"}]}"#, nil),
        (200, #"{"unexpected":true}"#, "unerwartete Antwort"),
        (401, "fixture", "Schlüssel abgelehnt"),
        (403, "fixture", "Schlüssel abgelehnt"),
        (402, "fixture", "Kein Jev-Guthaben"),
        (429, "fixture", "Zu viele Anfragen"),
        (503, "fixture", "gerade nicht bestätigen"),
    ]
    for (status, body, expected) in cases {
        let jev = JevRecognition(key: "fixture-jev-abcd") { request in
            try require(request.url?.absoluteString == "https://api.typesafe.ai/v1/models" &&
                        request.httpMethod == "GET" && request.httpBody == nil &&
                        request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-jev-abcd",
                        "Jev check uses only the authenticated model catalogue")
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
        let failure: String?
        do {
            try await jev.checkConnection()
            failure = nil
        } catch { failure = error.localizedDescription }
        try require(expected.map { failure?.contains($0) == true } ?? (failure == nil),
                    "Jev check maps HTTP \(status) to the expected state")
    }
    let offline = JevRecognition(key: "fixture-jev-abcd") { _ in
        throw URLError(.notConnectedToInternet)
    }
    do {
        try await offline.checkConnection()
        throw Invalid()
    } catch let error as MeetingError {
        try require(error.localizedDescription.contains("Keine Internetverbindung"), "Jev check identifies offline state")
    }
}

private func processLifecycle() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appending(path: "claude-fixture")
    let log = root.appending(path: "pids")
    let script = """
        #!/usr/bin/python3
        import json, os, sys, time
        with open(\(String(reflecting: log.path)), "a") as out:
            out.write(str(os.getpid()) + "\\n")
        schema = json.loads(sys.argv[sys.argv.index("--json-schema") + 1])
        for line in sys.stdin:
            query = json.loads(line)["message"]["content"]
            if "Crash-This-Fixture" in query:
                time.sleep(0.05)
                sys.exit(22)
            if "Hang-This-Fixture" in query:
                time.sleep(20)
            data = {"d":None,"t":"16:30","m":25} if "t" in schema["properties"] else {"s":"Release","p":[],"u":[],"v":[],"x":[],"a":None,"r":None}
            print(json.dumps({"type":"result","is_error":False,"structured_output":data}),flush=True)
        """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let worker = WarmClaude(executable: executable)
    defer { worker.shutdown() }
    let catalog = RecognitionCatalog(presets: [])
    await worker.warm()
    _ = try await worker.analyze("Erste Analyse", context: context, catalog: catalog)
    _ = try await worker.analyze("Zweite Analyse", context: context, catalog: catalog)
    func pids() throws -> [Int32] { try String(contentsOf: log, encoding: .utf8).split(whereSeparator: \.isNewline).compactMap { Int32($0) } }
    try require(try pids().count == 2, "two warm processes are reused")
    do {
        _ = try await worker.analyze("Crash-This-Fixture", context: context, catalog: catalog)
        throw Invalid()
    } catch is MeetingError {}
    _ = try await worker.analyze("Nach dem Absturz", context: context, catalog: catalog)
    try require(try pids().count == 4, "both lanes restart after an aborted pair")
    let pending = Task { try await worker.analyze("Hang-This-Fixture", context: context, catalog: catalog) }
    try await Task.sleep(for: .milliseconds(80))
    pending.cancel()
    do { _ = try await pending.value; throw Invalid() }
    catch is CancellationError {}
    worker.shutdown()
    for pid in try pids() { try require(kill(pid, 0) != 0 && errno == ESRCH, "child \(pid) reaped") }
}

func onDeviceSmoke() async throws {
    guard OnDeviceSentence.isAvailable else { print(OnDeviceSentence.availability); return }
    let result = try await OnDeviceSentence.analyze("Sprint Review morgen um 13:15", context: context,
                                                   catalog: RecognitionCatalog(presets: []))
    print(result.fields.title)
}
