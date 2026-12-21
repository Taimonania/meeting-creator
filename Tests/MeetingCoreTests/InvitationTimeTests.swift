import Foundation
import MeetingCore

func invitationTimeChecks() throws -> Int {
    let clocks = [("1030", 630), ("10:30", 630), ("930", 570), ("9", 540), ("00:00", 0), ("23:59", 1439)]
    let durations = [("45", 45), ("45 min", 45), ("1h", 60), ("1:30", 90), ("1 h 30 min", 90),
                     ("1,5 h", 90), ("3 h 45 min", 225), ("23:59", 1439)]
    for (input, expected) in clocks {
        try expectTime(try InvitationTime.parseClock(input) == expected, input)
    }
    for (input, expected) in durations {
        try expectTime(try InvitationTime.parseDuration(input) == expected, input)
    }

    let invalidClocks = ["", "9:5", "24:00", "12:60", "2430", "Freitag", "10:00 Uhr"]
    let invalidDurations = ["", "0", "-5", "1:60", "1 h 60 min", "24h", "1,23 h", "viele", "99999999999"]
    for input in invalidClocks { try rejectsTime(input) { try InvitationTime.parseClock(input) } }
    for input in invalidDurations { try rejectsTime(input) { try InvitationTime.parseDuration(input) } }

    let initial = InvitationTime(start: 600, duration: 45)
    let moved = try initial.editing(.start, text: "1030")
    try expectTime(moved.start == 630 && moved.duration == 45 && moved.end == 675, "Move keeps duration")
    let ended = try moved.editing(.end, text: "12:00")
    try expectTime(ended.start == 630 && ended.duration == 90 && ended.end == 720, "End adjusts duration")
    let prolonged = try ended.editing(.duration, text: "3 h 45 min")
    try expectTime(prolonged.end == 855 && prolonged.display(.duration) == "3 h 45 min", "Duration adjusts end")
    try expectTime(try prolonged.editing(.start, text: "10:30", step: 15).end == 870, "Increase start 15 minutes")
    try expectTime(try prolonged.editing(.end, text: prolonged.display(.end), step: -15).duration == 210,
                   "Decrease end 15 minutes")
    try expectTime(try prolonged.editing(.duration, text: prolonged.display(.duration), step: 15).end == 870,
                   "Increase duration 15 minutes")
    try rejectsTime("End before start") { try moved.editing(.end, text: "09:00") }
    try rejectsTime("End at start") { try moved.editing(.end, text: "10:30") }
    try rejectsTime("Move crosses midnight") { try moved.editing(.start, text: "23:45") }
    try rejectsTime("Duration ends at midnight") { try moved.editing(.duration, text: "13:30") }
    let empty = InvitationTime(start: nil, duration: 30)
    try rejectsTime("End needs a start") { try empty.editing(.end, text: "11:00") }
    try expectTime(try empty.editing(.duration, text: "1h").start == nil, "Duration before start")
    try expectTime(try empty.editing(.start, text: "0630").end == 420, "Start outside default band")
    let zone = try TimeZone(identifier: "Europe/Berlin").unwrapTime()
    let context = MeetingSentence(now: Date(timeIntervalSince1970: 0), timeZone: zone)
    var fields = SentenceFields()
    fields.date = "2027-03-28"
    let dst = try context.day(from: fields)
    let draft = SentenceResolution(title: "Review", day: dst, minutes: prolonged.start, duration: prolonged.duration)
    let sentence = draft.sentence(using: context)
    try expectTime(sentence.contains(MeetingSentence.clock(prolonged.start!)) &&
                   sentence.contains("\(prolonged.duration) min"),
                   "The displayed sentence retains the edited time and duration")
    try rejectsTime("Time change between start and end") {
        try InvitationTime(start: 90, duration: 120).checkCalendarDay(dst, using: context)
    }
    return clocks.count + durations.count + invalidClocks.count + invalidDurations.count + 15
}

func timeBandViewportChecks() throws -> Int {
    let standard = TimeBandViewport.standard
    try expectTime(standard.range == 480..<1200, "Default is 08:00 to 20:00")
    let samples: [(Int?, Int, Range<Int>)] = [
        (nil, 30, 480..<1200),
        (18 * 60, 30, 480..<1200),
        (7 * 60, 30, 390..<1110),
        (0, 30, 0..<720),
        (22 * 60, 60, 690..<1410),
        (23 * 60 + 30, 29, 720..<1440),
        (4 * 60, 800, 210..<930),
        (0, 720, 0..<720),
    ]
    for (start, duration, expected) in samples {
        let viewport = standard.revealing(InvitationTime(start: start, duration: duration))
        try expectTime(viewport.range == expected && viewport.hours == standard.hours, "Reveal without changing the time scale")
    }
    let custom = TimeBandViewport(start: 6 * 60, hours: 8)
    try expectTime(custom.range == 360..<840, "Custom start and span")
    try expectTime(custom.shifted(by: 60).range == 420..<900, "Pan preserves the span")
    try expectTime(custom.shifted(by: Int.min).range == 0..<480, "Pan clamps to midnight on the left")
    try expectTime(custom.shifted(by: Int.max).range == 960..<1440, "Pan clamps to midnight on the right")
    try expectTime(TimeBandViewport(start: 18 * 60, hours: 100).range == 720..<1440, "Settings clamp length and start")
    return samples.count + 6
}

func timeBandAxisChecks() throws -> Int {
    let normal = TimeBandViewport.standard
    let samples: [(TimeBandViewport, CGFloat, CGFloat, [Int])] = [
        (normal, 318, 10, Array(8...20)),
        (TimeBandViewport(start: 360, hours: 8), 319.5, 10, Array(6...14)),
        (normal.shifted(by: -30), 318, 10, Array(8...19)),
        (normal, 180, 10, Array(stride(from: 8, through: 20, by: 2))),
        (normal, 318, 0, Array(9...19)),
    ]
    for (viewport, width, gutter, expectedHours) in samples {
        let scale = TimeBandScale(viewport: viewport, width: width)
        let labels = scale.labels(labelWidth: 18, gutter: gutter)
        try expectTime(labels.map { $0.minute / 60 } == expectedHours, "Hour labels at width \(width) and start \(viewport.start)")
        for label in labels {
            let tick = scale.ticks.first { $0.minute == label.minute }
            let expectedX = CGFloat(label.minute - viewport.start) * width / CGFloat(viewport.range.count)
            try expectTime(tick.map { abs($0.x - label.x) <= 0.5 } == true && abs(label.x - expectedX) <= 0.5,
                           "Hour \(label.minute / 60) is centered on its tick")
        }
    }
    return samples.count
}

func timeBandGestureChecks() throws -> Int {
    let initial = InvitationTime(start: 600, duration: 90)
    let cases: [(TimeBandGesture, Int, Int?, InvitationTime)] = [
        (.empty, 795, nil, .init(start: 795, duration: 90)),
        (.empty, 900, 60, .init(start: 900, duration: 60)),
        (.empty, 960, -60, .init(start: 900, duration: 60)),
        (.empty, 900, 0, .init(start: 900, duration: 15)),
        (.move, 620, 30, .init(start: 630, duration: 90)),
        (.leading, 600, -30, .init(start: 570, duration: 120)),
        (.trailing, 690, 15, .init(start: 600, duration: 105)),
        (.move, 600, nil, initial),
        (.empty, 1439, 15, .init(start: 1424, duration: 15)),
    ]
    for (gesture, minute, delta, expected) in cases {
        let result = try gesture.applying(to: initial, at: minute, delta: delta).checked()
        try expectTime(result == expected, "Time band gesture \(gesture) at \(minute) with offset \(String(describing: delta))")
    }
    return cases.count
}

private struct InvitationTimeFailure: LocalizedError {
    let example: String
    var errorDescription: String? { "Invitation time case failed: \(example)" }
}

private func expectTime(_ condition: Bool, _ example: String) throws {
    guard condition else { throw InvitationTimeFailure(example: example) }
}

private func rejectsTime(_ example: String, _ check: () throws -> Any) throws {
    do { _ = try check() }
    catch is MeetingError { return }
    throw InvitationTimeFailure(example: example)
}

private extension Optional {
    func unwrapTime() throws -> Wrapped {
        guard let self else { throw InvitationTimeFailure(example: "Berlin time zone") }
        return self
    }
}
