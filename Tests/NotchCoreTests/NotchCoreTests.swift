import XCTest
@testable import NotchCore

final class NotchCoreTests: XCTestCase {
    func testParsesAndSortsLRC() {
        let lines = parseLRC("[ar:Someone]\n[00:10.50] Second\n[00:01.00][00:20,00] Repeated\n[00:15.00]\n")
        XCTAssertEqual(lines.map(\.text), ["Repeated", "Second", "", "Repeated"])
        XCTAssertEqual(lines[1].time, 10.5)
        XCTAssertEqual(lines[3].time, 20)
    }

    func testLyricIndex() {
        let lines = [LyricLine(time: 1, text: "a"), LyricLine(time: 5, text: "b")]
        XCTAssertNil(lyricIndex(in: lines, at: 0.5))
        XCTAssertEqual(lyricIndex(in: lines, at: 1), 0)
        XCTAssertEqual(lyricIndex(in: lines, at: 4.9), 0)
        XCTAssertEqual(lyricIndex(in: lines, at: 500), 1)
        XCTAssertNil(lyricIndex(in: [], at: 3))
    }

    private func event(_ tool: String, _ input: String) -> ClaudeEvent {
        let json = #"{"hook_event_name":"PermissionRequest","session_id":"s","cwd":"/a/proj","tool_name":"\#(tool)","tool_input":\#(input)}"#
        return ClaudeEvent(json: Data(json.utf8))!
    }

    func testSummaries() {
        let longCommand = String(repeating: "x", count: 5000)
        XCTAssertEqual(event("Bash", #"{"command":"\#(longCommand)"}"#).summary, longCommand)
        XCTAssertEqual(event("Edit", #"{"file_path":"/a/proj/src/x.swift"}"#).summary, "Edit src/x.swift")
        XCTAssertEqual(event("Write", #"{"file_path":"/elsewhere/x"}"#).summary, "Write /elsewhere/x")
        XCTAssertEqual(event("mcp__x__y", #"{"b":1,"a":2}"#).summary, #"mcp__x__y {"a":2,"b":1}"#)
        XCTAssertEqual(event("Bash", "{}").project, "proj")
    }

    func testPromptsWithMoreThanYesOrNoStayInClaude() {
        XCTAssertFalse(event("AskUserQuestion", "{}").isApprovableFromNotch)
        XCTAssertFalse(event("ExitPlanMode", "{}").isApprovableFromNotch)
        XCTAssertTrue(event("Bash", "{}").isApprovableFromNotch)
        XCTAssertFalse(event("mcp__computer-use__request_full_control", "{}").isApprovableFromNotch)
        XCTAssertFalse(event("mcp__computer-use__request_access", "{}").isApprovableFromNotch)
        XCTAssertTrue(event("mcp__computer-use__app_click", "{}").isApprovableFromNotch)
    }

    func testActivity() {
        XCTAssertEqual(event("Bash", #"{"command":"ls","description":"List files"}"#).activity, "List files")
        XCTAssertEqual(event("Bash", #"{"command":"ls"}"#).activity, "Running ls")
        XCTAssertEqual(event("Edit", #"{"file_path":"/a/proj/src/x.swift"}"#).activity, "Editing x.swift")
        XCTAssertEqual(event("mcp__purdue__dining_menu", "{}").activity, "purdue: dining menu")
        XCTAssertEqual(event("mcp__83947818-2db1-4e03-9faa-fff204e64fd1__create_task", "{}").activity, "create task")
    }

    func testParsesQuestions() {
        let input = #"{"questions":[{"question":"Which color?","header":"Color","multiSelect":true,"options":[{"label":"Red","description":"Warm"},{"label":"Blue"}]}]}"#
        let questions = event("AskUserQuestion", input).questions
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(questions[0].question, "Which color?")
        XCTAssertEqual(questions[0].options.map(\.label), ["Red", "Blue"])
        XCTAssertEqual(questions[0].options[0].detail, "Warm")
        XCTAssertTrue(questions[0].multiSelect)
        XCTAssertTrue(event("Bash", input).questions.isEmpty)
        let tooMany = #"{"questions":[{"question":"q","options":[{"label":"a"},{"label":"b"},{"label":"c"},{"label":"d"},{"label":"e"}]}]}"#
        XCTAssertTrue(event("AskUserQuestion", tooMany).questions.isEmpty)
        XCTAssertTrue(event("AskUserQuestion", #"{"questions":[{"question":"q"}]}"#).questions.isEmpty)
    }

    func testQuestionDecisionKeepsInputAndAddsAnswers() throws {
        let data = questionDecision(toolInput: ["questions": [["question": "Which color?"]]], answers: ["Which color?": "Blue"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let output = try XCTUnwrap(object["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(output["decision"] as? [String: Any])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        let input = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        XCTAssertEqual(input["answers"] as? [String: String], ["Which color?": "Blue"])
        XCTAssertNotNil(input["questions"])
        XCTAssertEqual(ClaudeQuestion.answer(["Red", "Blue"]), "Red, Blue")
    }

    func testChangedFileOnlyForEditingTools() {
        XCTAssertEqual(event("Edit", #"{"file_path":"/f"}"#).changedFile, "/f")
        XCTAssertNil(event("Read", #"{"file_path":"/f"}"#).changedFile)
    }

    func testDecisionJSON() throws {
        func behavior(_ data: Data) throws -> [String: Any] {
            let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let specific = root["hookSpecificOutput"] as! [String: Any]
            XCTAssertEqual(specific["hookEventName"] as? String, "PermissionRequest")
            return specific["decision"] as! [String: Any]
        }
        XCTAssertEqual(try behavior(permissionDecision(allow: true))["behavior"] as? String, "allow")
        XCTAssertEqual(try behavior(permissionDecision(allow: false))["behavior"] as? String, "deny")
    }

    func testBadPayloadIsRejected() {
        XCTAssertNil(ClaudeEvent(json: Data("nope".utf8)))
        XCTAssertNil(ClaudeEvent(json: Data("{}".utf8)))
    }

    func testDurations() {
        XCTAssertEqual(doneDuration(10.2), "Done in 10 s")
        XCTAssertEqual(doneDuration(125), "Done in 2 min")
        XCTAssertEqual(doneDuration(3720), "Done in 1 h 2 min")
    }

    func testFocusParsing() {
        let on = #"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.work"}}]}]}"#
        XCTAssertEqual(activeFocusMode(assertions: Data(on.utf8)), "com.apple.focus.work")
        XCTAssertNil(activeFocusMode(assertions: Data(#"{"data":[{"storeAssertionRecords":[]}]}"#.utf8)))
        let names = #"{"data":[{"modeConfigurations":{"a":{"mode":{"name":"Work"}}}}]}"#
        XCTAssertEqual(focusModeNames(configurations: Data(names.utf8)), ["a": "Work"])
    }

    private func sine(_ frequency: Double, amplitude: Float = 1, count: Int = 1024, rate: Double = 48_000) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    func testSpectrumPutsToneInItsBand() {
        let spectrum = Spectrum()
        for (frequency, band) in [(80.0, 0), (250.0, 1), (900.0, 2), (3_000.0, 3), (9_000.0, 4)] {
            let decibels = spectrum.decibels(sine(frequency), sampleRate: 48_000)
            XCTAssertEqual(decibels.firstIndex(of: decibels.max()!), band, "\(frequency) Hz")
            XCTAssertEqual(decibels[band], 0, accuracy: 3, "full-scale sine reads about 0 dB")
        }
        XCTAssertTrue(spectrum.decibels([Float](repeating: 0, count: 1024), sampleRate: 48_000).allSatisfy { $0 < -100 })
    }

    func testBandMeterRisesFastAndFallsSlowly() {
        var meter = BandMeter(count: 1)
        let up = meter.update([0])[0]
        XCTAssertGreaterThan(up, 0.6)
        let down = meter.update([-40])[0]
        XCTAssertLessThan(down, up)
        XCTAssertGreaterThan(down, up * 0.7)
        for _ in 0..<40 { _ = meter.update([-40]) }
        XCTAssertLessThan(meter.levels[0], 0.05)
    }

    private func notificationPlist(_ request: [String: Any], app: String = "com.hnc.discord") throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["app": app, "date": 815_804_762.5, "req": request],
                                           format: .binary, options: 0)
    }

    func testReadsNotificationRecords() throws {
        let note = try XCTUnwrap(SystemNotification(id: 7, plist: notificationPlist(["titl": "Sam", "subt": "#general", "body": "you up?"])))
        XCTAssertEqual(note.id, 7)
        XCTAssertEqual(note.bundleID, "com.hnc.discord")
        XCTAssertEqual(note.headline, "Sam")
        XCTAssertEqual(note.detail, "#general — you up?")
        XCTAssertEqual(note.date.timeIntervalSinceReferenceDate, 815_804_762.5)

        let untitled = try XCTUnwrap(SystemNotification(id: 8, plist: notificationPlist(["subt": "Reminder", "body": "Quiz at 3"])))
        XCTAssertEqual(untitled.headline, "Reminder")
        XCTAssertEqual(untitled.detail, "Quiz at 3")

        XCTAssertNil(SystemNotification(id: 9, plist: try notificationPlist([:])))
        XCTAssertNil(SystemNotification(id: 10, plist: Data("junk".utf8)))
    }

    func testResultPreview() {
        let reply = """
        ## Summary

        The agent icons now sit **centred** in the gap; see [Views.swift](Sources/Views.swift:12).
        - It's installed and `pushed`.

        | a | b |
        """
        XCTAssertEqual(ClaudeEvent.preview(reply),
                       "The agent icons now sit centred in the gap; see Views.swift. It's installed and pushed.")
        XCTAssertEqual(ClaudeEvent.preview("```\ncode\n```\n1. First step"), "First step")
        let json = #"{"hook_event_name":"Stop","session_id":"s","cwd":"/a","last_assistant_message":"**Done.** All good"}"#
        XCTAssertEqual(ClaudeEvent(json: Data(json.utf8))?.resultPreview, "Done. All good")
    }

    func testLastReplyInTranscript() throws {
        let path = NSTemporaryDirectory() + "notch-transcript-\(UUID()).jsonl"
        let lines = [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"First answer"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Final answer"},{"type":"tool_use"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use"}]}}"#,
            #"{"type":"user","message":{"content":"ok"}}"#,
        ]
        try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ClaudeEvent.lastReply(inTranscript: path), "Final answer")
    }

    func testQuestionLines() {
        XCTAssertEqual(QuestionLayout.lines("Short one?", perLine: 48, max: 4), 1)
        XCTAssertEqual(QuestionLayout.lines(String(repeating: "word ", count: 20), perLine: 48, max: 4), 3)
        XCTAssertEqual(QuestionLayout.lines(String(repeating: "word ", count: 200), perLine: 48, max: 4), 4)
    }

    func testClaudeUsageReading() {
        let future = Date().timeIntervalSince1970 + 3600
        let limits: [String: Any] = [
            "five_hour": ["used_percentage": 34, "resets_at": future],
            "seven_day": ["used_percentage": 61, "resets_at": "2030-01-01T00:00:00Z"],
        ]
        let reading = UsageReading.claude(limits)
        XCTAssertEqual(reading?.percent, 61)
        XCTAssertEqual(reading?.window, "week")
        // A window that already reset reads as empty.
        let past = UsageReading(percent: 90, resetsAt: Date(timeIntervalSinceNow: -5), window: "5h")
        XCTAssertEqual(past.current().percent, 0)
        XCTAssertEqual(UsageReading.date(NSNumber(value: 1_797_237_156_000))?.timeIntervalSince1970, 1_797_237_156)
    }
}
