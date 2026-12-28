import AppKit
#if canImport(FoundationModels)
import FoundationModels
#endif
import Testing
@testable import Isola

@MainActor @Suite(.serialized) final class MediaDevAuditTests {
    private let box = DefaultsBox()
    private func prefs() -> Preferences { Preferences(defaults: box.make()) }
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: directory) }

    // MARK: Visualizer

    private func visualizer() -> AudioVisualizer {
        let p = prefs()
        p.realAudioVisualizer = true
        let v = AudioVisualizer(preferences: p)
        v.openTap = { true }
        return v
    }

    @Test func stoppedVisualizerStaysEmpty() async throws {
        let v = visualizer()
        v.start()
        v.publish([0.5, 0.5, 0.5, 0.5, 0.5])
        #expect(v.levels.count == 5)
        v.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(v.levels.isEmpty)
    }

    @Test func silentTapGivesUpButIsTriedAgain() {
        let v = visualizer()
        v.start()
        for _ in 0...180 { v.publish([0, 0, 0, 0, 0]) }
        #expect(v.levels.isEmpty && !v.isRunning)   // the bars stayed animated throughout
        v.start()
        #expect(!v.isRunning)
        v.resetFailure()   // music stopped
        v.start()
        #expect(v.isRunning)
        v.publish([1, 0, 0, 0, 0])
        v.stop()
        v.start()
        for _ in 0...200 { v.publish([0, 0, 0, 0, 0]) }
        #expect(v.isRunning)   // heard before: just a quiet passage
        v.stop()
    }

    @Test func tapRunsOnlyWhileItsBarsShow() async throws {
        let p = prefs()
        p.realAudioVisualizer = true
        let model = IslandModel()
        let media = MediaService(model: model, preferences: p)
        media.visualizer.openTap = { true }
        func update(_ playing: Bool) -> MediaService.Update {
            MediaService.parse(line: Data(#"{"title":"T","playing":\#(playing)}"#.utf8))!
        }
        media.apply(update(true))
        #expect(media.visualizer.isRunning)
        model.expand()
        try await Task.sleep(for: .milliseconds(300))
        #expect(media.visualizer.isRunning)   // short cover-ups don't restart it
        try await Task.sleep(for: .seconds(2.2))
        #expect(!media.visualizer.isRunning)
        model.collapse()
        try await Task.sleep(for: .milliseconds(50))
        #expect(media.visualizer.isRunning)
        model.isShown = false
        try await Task.sleep(for: .seconds(2.5))
        #expect(!media.visualizer.isRunning)
        model.isShown = true
        try await Task.sleep(for: .milliseconds(50))
        #expect(media.visualizer.isRunning)
        media.apply(update(false))
        #expect(media.visualizer.isRunning)    // the bars fall with the fading sound first
        try await Task.sleep(for: .seconds(1))
        #expect(!media.visualizer.isRunning)
    }

    @Test func barsRiseFromRestAndFallSmoothly() {
        let v = visualizer()
        v.start()
        v.publish([1, 1, 1, 1, 1])
        let first = v.levels[0]
        #expect(first > 0 && first < 1)   // the first reading doesn't jump to full height
        v.publish([0, 0, 0, 0, 0])
        #expect(v.levels[0] > 0.3)        // nor does silence drop it flat in one frame
        v.stop()
        v.start()
        #expect(v.levels == [0, 0, 0, 0, 0])   // a known-good tap starts at rest, not with animated bars
        v.stop()
    }

    // MARK: Now Playing

    @Test func helperOutputSplitsIntoLines() {
        var buffer = LineBuffer()
        func add(_ s: String) -> [String] { buffer.append(Data(s.utf8)).map { String(decoding: $0, as: UTF8.self) } }
        #expect(add("ab").isEmpty)
        #expect(add("c\nde\nf") == ["abc", "de"])
        #expect(add("\n") == ["f"])
        #expect(add("x\n") == ["x"])
    }

    @Test func pausedPlayerDoesNotCount() throws {
        let update = try #require(MediaService.parse(line: Data(#"{"playing":false,"rate":1,"elapsed":10,"timestamp":1000,"duration":300}"#.utf8)))
        #expect(MediaService.elapsed(try #require(update.nowPlaying), at: Date(timeIntervalSince1970: 1060)) == 10)
    }

    @Test func playbackTimes() {
        #expect(MediaWidget.format(65) == "1:05")
        #expect(MediaWidget.format(3599) == "59:59")
        #expect(MediaWidget.format(6100) == "1:41:40")
    }

    // MARK: AI and translation

    #if canImport(FoundationModels)
    @Test func aiErrorsOfMacOS27() {
        guard #available(macOS 27, *) else { return }
        let tooLong = LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: ""))
        #expect(AIService.message(for: tooLong).contains("too long"))
        #expect(AIService.message(for: LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: ""))).contains("can't help"))
        #expect(AIService.message(for: URLError(.timedOut)).contains("Try again"))
    }
    #endif

    @Test func summarizesWhatWasCopiedLast() {
        let old = ClipItem(kind: .text, text: "pinned", date: .init(timeIntervalSince1970: 1), isPinned: true)
        let new = ClipItem(kind: .text, text: "copied", date: .init(timeIntervalSince1970: 2))
        let link = ClipItem(kind: .url, text: "https://x", date: .init(timeIntervalSince1970: 3))
        #expect(AIService.latestText([old, new]) == "copied")
        #expect(AIService.latestText([old, new, link]) == nil)
    }

    @Test func newSelectionStartsOver() {
        let ai = AIService(model: IslandModel(), preferences: prefs())
        #expect(ai.isEmpty)
        ai.prompt = "old question"
        ai.attach("text")
        #expect(ai.prompt.isEmpty && ai.attachedText == "text" && !ai.isEmpty)
        ai.prompt = "draft"
        ai.attach(nil)
        #expect(ai.attachedText == nil && ai.prompt == "draft")
    }

    @Test func translationBelongsToTheTextLookedUp() {
        let p = prefs()
        p.translateTarget = "en"
        let t = TranslateService(model: IslandModel(), preferences: p)
        let german = "Das ist ein ganz normaler deutscher Satz."
        t.lookUp(german)
        #expect(t.isTranslating)
        t.query += " x"   // still typing
        t.receive(translation: "stale", for: "something else")
        #expect(t.isTranslating && t.translation == nil)
        t.receive(translation: "done", for: german, source: .init(identifier: "de"))
        #expect(!t.isTranslating && t.translation == "done" && t.sourceLanguage == "DE")
        let long = String(repeating: "Das ist ein ganz normaler Satz. ", count: 30).trimmingCharacters(in: .whitespaces)
        t.lookUp(long)
        #expect(t.pending == long)
        t.lookUp("This is a perfectly ordinary English sentence with many words.")
        #expect(!t.isTranslating && !t.translationFailed)   // "Already in English"
    }

    // MARK: Developer activities

    private func run(_ id: Int, _ conclusion: String, status: String = "completed") -> CIRun {
        CIRun(id: id, repo: "o/r", status: status, conclusion: conclusion, workflow: "w\(id)", url: "https://x")
    }

    @Test func oneCIPopupAndAFailureWins() {
        #expect(DevActivities.ciPopup([run(1, "success"), run(2, "failure"), run(3, "success")])?.mark == .cross)
        #expect(DevActivities.ciPopup([run(1, "neutral"), run(2, "success")])?.mark == .check)
        #expect(DevActivities.ciPopup([run(1, "neutral"), run(2, "cancelled"), run(3, "skipped")]) == nil)
        #expect(run(1, "", status: "in_progress").outcome == .running && run(1, "timed_out").outcome == .failed)
    }

    /// A stand-in for gh that answers from a script.
    private func gh(_ script: String) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "gh")
        try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    @Test func ciPolling() async throws {
        let p = prefs()
        p.setEnabled(.devActivities, true)
        let model = IslandModel()
        let dev = DevActivities(model: model, preferences: p)
        var seen: [String: [Int: String]] = [:]
        func json(_ id: Int) -> String {
            #"echo '[{"databaseId":\#(id),"status":"completed","conclusion":"failure","workflowName":"CI","url":"https://x"\#(id == 2 ? #","startedAt":"2026-12-10T10:00:00Z","updatedAt":"2026-12-10T10:05:00Z""# : "")}]'"#
        }
        await dev.poll(["o/r"], gh: try gh("exit 4"), seen: &seen)
        #expect(dev.ghProblem == "Sign in with gh auth login" && dev.ciRuns.isEmpty)
        await dev.poll(["o/r"], gh: try gh("exit 1"), seen: &seen)
        #expect(dev.ghProblem == "Can't load CI from GitHub")
        await dev.poll(["o/r"], gh: try gh(json(1)), seen: &seen)
        #expect(dev.ghProblem == nil && dev.ciRuns.map(\.id) == [1])
        #expect(model.activities.isEmpty)   // just added: its old runs don't pop up
        await dev.poll(["o/r"], gh: try gh("exit 1"), seen: &seen)
        #expect(dev.ghProblem == nil && dev.ciRuns.map(\.id) == [1])   // offline: the last result stays
        await dev.poll(["o/r"], gh: try gh(json(2)), seen: &seen)
        #expect(model.activities.map(\.id) == ["dev.ci"])
        #expect(dev.ciRuns.first?.updated == ISO8601DateFormatter().date(from: "2026-12-10T10:05:00Z"))
    }

    @Test func claudeSessionsEndQuietly() {
        let model = IslandModel()
        let dev = DevActivities(model: model, preferences: prefs())
        dev.apply(.claude(state: .idle, project: "unknown"))
        dev.apply(.claude(state: .working, project: "a"))
        dev.apply(.claude(state: .idle, project: "a"))   // interrupted: Claude sends no Stop
        #expect(dev.claude.map(\.state) == [.done] && model.activities.isEmpty)
        dev.apply(.claude(state: .waiting, project: "a"))
        dev.apply(.claude(state: .idle, project: "a"))
        #expect(dev.claude.map(\.state) == [.waiting])
        dev.apply(.claude(state: .ended, project: "a"))
        #expect(dev.claude.isEmpty)   // closed or cleared: the row goes
    }

    @Test func claudeSessionsInOneProjectStaySeparate() throws {
        let dev = DevActivities(model: IslandModel(), preferences: prefs())
        dev.apply(.claude(state: .working, project: "app", session: "1"))
        dev.apply(.claude(state: .waiting, project: "app", session: "2"))
        #expect(Set(dev.claude.map(\.state)) == [.working, .waiting])
        dev.apply(.claude(state: .ended, project: "app", session: "2"))
        #expect(dev.claude.map(\.id) == ["1"])
    }

    @Test func turnTimerSurvivesToolCallsAndQuestions() throws {
        let dev = DevActivities(model: IslandModel(), preferences: prefs())
        dev.apply(.claude(state: .working, project: "app", session: "1"))
        let started = try #require(dev.claude.first?.started)
        Thread.sleep(forTimeInterval: 0.01)
        for state: ClaudeSession.State in [.working, .waiting, .working] { dev.apply(.claude(state: state, project: "app", session: "1")) }
        #expect(dev.claude.first?.started == started)
        dev.apply(.claude(state: .done, project: "app", session: "1"))
        dev.apply(.claude(state: .working, project: "app", session: "1"))
        #expect(try #require(dev.claude.first?.started) > started)   // a new prompt starts a new turn
    }

    @Test func alertsRememberTheApp() {
        let model = IslandModel()
        let dev = DevActivities(model: model, preferences: prefs())
        dev.apply(.claude(state: .waiting, project: "a", app: "com.apple.Terminal"))
        #expect(model.current?.opens == "com.apple.Terminal")
        dev.apply(.claude(state: .done, project: "a"))   // an event without the app keeps the session's
        #expect(model.current?.opens == "com.apple.Terminal" && dev.claude.first?.app == "com.apple.Terminal")
    }

    @Test func onlyAPeekingAlertWithARunningAppIsClickable() {
        let model = IslandModel()
        let dev = DevActivities(model: model, preferences: prefs())
        dev.apply(.claude(state: .waiting, project: "a", app: "com.apple.Terminal"))
        #expect(model.clickTarget(isRunning: { _ in true }) == "com.apple.Terminal")
        #expect(model.clickTarget(isRunning: { _ in false }) == nil)
        model.expand()
        #expect(model.clickTarget(isRunning: { _ in true }) == nil)
        model.collapse()
        dev.apply(.claude(state: .waiting, project: "b"))
        #expect(model.clickTarget(isRunning: { _ in true }) == nil)
        #expect(!DevActivities.bringForward("does.not.exist"))
    }

    @Test func emptyTokenMatchesNothing() {
        #expect(DevActivities.parse(URL(string: "isola://claude?state=waiting&token=")!, token: "") == nil)
    }

    @Test func claudeHooksCoverEveryEnd() {
        let json = DevActivities.claudeHooksSnippet(scriptPath: "/x")
        for part in ["PostToolUseFailure", "SessionEnd", "claude ended", "worker_permission_prompt|elicitation_dialog", "idle_prompt"] {
            #expect(json.contains(part), "\(part)")
        }
    }

    /// Runs the bundled hook with Isola, the token and `open` replaced, and returns the URL it would open.
    private func hook(_ args: [String], stdin: String?, app: String? = nil) throws -> String {
        let source = try #require(Bundle.main.url(forResource: "isola-hook", withExtension: nil))
        var script = try String(contentsOf: source, encoding: .utf8)
        for (real, fake) in [("/usr/bin/pgrep -qx -U $UID Isola", "true"), ("/usr/bin/open -g", "print -r --"),
                             (#"$(/bin/cat "$HOME/Library/Application Support/Isola/hook-token" 2>/dev/null)"#, "T")] {
            try #require(script.contains(real))
            script = script.replacingOccurrences(of: real, with: fake)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "hook"), input = directory.appending(path: "stdin")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try (stdin ?? "").write(to: input, atomically: true, encoding: .utf8)
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = ["-f", file.path] + args
        p.standardInput = try FileHandle(forReadingFrom: input)
        p.standardOutput = out
        // Set by whatever started the tests, and the hook reports it.
        var environment = ProcessInfo.processInfo.environment
        environment["__CFBundleIdentifier"] = app
        p.environment = environment
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func hookReportsClaude() throws {
        let json = #"{"session_id":"x","cwd":"/Users/me/My App","notification_type":"TYPE"}"#
        func url(_ state: String, _ type: String) throws -> String {
            try hook(["claude", state], stdin: json.replacingOccurrences(of: "TYPE", with: type))
        }
        #expect(try url("waiting", "permission_prompt") == "isola://claude?state=waiting&project=My%20App&session=x&token=T")
        #expect(try hook(["claude", "done"], stdin: json, app: "com.apple.Terminal")
            == "isola://claude?state=done&project=My%20App&session=x&app=com.apple.Terminal&token=T")
        // Also with the old snippet, which has no matcher.
        #expect(try url("waiting", "idle_prompt").contains("state=idle"))
        for type in ["auth_success", "agent_completed", "computer_use_enter"] { #expect(try url("waiting", type).isEmpty, "\(type)") }
        #expect(try url("waiting", "agent_needs_input").contains("state=waiting"))
        #expect(try hook(["claude", "waiting"], stdin: "{}").contains("state=waiting"))   // a Claude too old to say why
        #expect(try url("ended", "").contains("state=ended"))
        #expect(try hook(["claude", "working"], stdin: #"{"cwd":"/a/b","tool_response":""# + String(repeating: "x", count: 1_000_000) + #""}"#)
            == "isola://claude?state=working&project=b&token=T")
    }

    /// Payloads as each tool's documentation shows them.
    @Test func hookReportsOtherAssistants() throws {
        let codex = #"{"session_id":"x","turn_id":"t","transcript_path":null,"cwd":"/Users/me/app","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        #expect(try hook(["codex", "waiting"], stdin: codex) == "isola://codex?state=waiting&project=app&session=x&token=T")
        #expect(try hook(["codex", "ended"], stdin: codex).contains("state=ended"))
        let gemini = #"{"session_id":"x","cwd":"/Users/me/app","hook_event_name":"Notification","notification_type":"ToolPermission","message":"m"}"#
        #expect(try hook(["gemini", "waiting"], stdin: gemini) == "isola://gemini?state=waiting&project=app&session=x&token=T")
        let copilot = #"{"sessionId":"x","timestamp":1,"cwd":"/Users/me/app","hook_event_name":"Notification","message":"m","notification_type":"permission_prompt"}"#
        #expect(try hook(["copilot", "waiting"], stdin: copilot) == "isola://copilot?state=waiting&project=app&session=x&token=T")
        #expect(try hook(["other", "done"], stdin: copilot).isEmpty)
        // Cursor runs Claude Code's hooks too; a tool result that only mentions the field is still Claude's.
        #expect(try hook(["claude", "done"], stdin: #"{"conversation_id":"c","cursor_version":"1.7.2","cwd":"/a/b"}"#).isEmpty)
        #expect(try hook(["claude", "working"], stdin: #"{"cwd":"/a/b","tool_response":"{\"cursor_version\": \"1\"}"}"#).contains("project=b"))
    }

    @Test func assistantsDoNotMixUp() {
        let model = IslandModel()
        let dev = DevActivities(model: model, preferences: prefs())
        dev.apply(.claude(state: .waiting, project: "a", agent: .codex))
        dev.apply(.claude(state: .done, project: "a"))
        #expect(Set(dev.claude.map(\.agent)) == [.codex, .claude])
        #expect(Set(model.activities.map(\.id)) == ["dev.codex", "dev.claude"])
        dev.apply(.claude(state: .ended, project: "a", agent: .codex))   // interrupted while it asked
        #expect(dev.claude.map(\.agent) == [.claude])
    }

    @Test func hookReportsCommands() throws {
        // New snippet: the command on stdin.
        #expect(try hook(["command", "0", "12"], stdin: "A=1 npm run build --token abc\n") == "isola://command?exit=0&seconds=12&cmd=npm%20run&token=T")
        // Old snippet: the command as arguments, and a float from `typeset -F SECONDS`.
        #expect(try hook(["command", "1", "12.00004", "swift build -c release"], stdin: nil) == "isola://command?exit=1&seconds=12&cmd=swift%20build&token=T")
        #expect(try hook(["command", "0", "12", "sshpass hunter2"], stdin: nil).contains("cmd=sshpass&"))
        #expect(try hook(["command", "0", "12", "./x.sh tok123"], stdin: nil).contains("cmd=.%2Fx.sh&"))
        #expect(try hook(["command", "x", "12", "make"], stdin: nil).isEmpty)
    }

    // MARK: Focus

    private func coach() -> FocusCoach { FocusCoach(model: IslandModel(), preferences: prefs(), directory: directory) }

    @Test func sleepPausesFocusButNotABreak() {
        let sleep = { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil) }
        let coach = coach()
        coach.start()
        sleep()
        #expect(coach.isPaused)
        coach.skip()
        sleep()
        #expect(coach.phase == .breakTime && !coach.isPaused)
    }

    @Test func quittingCreditsTheSession() throws {
        let coach = coach()
        coach.start()
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(coach.phase == .idle)
        let saved = try JSONDecoder().decode(FocusCoach.Stats.self, from: Data(contentsOf: directory.appending(path: "focus.json")))
        #expect(saved.focusSeconds > 0)
        #expect(abs(saved.day.timeIntervalSinceNow) < 60)   // the moment, not midnight: survives a flight west
    }

    @Test func focusSummary() {
        #expect(FocusWidget.summary(seconds: 10, sessions: 0) == "Nothing yet today")
        #expect(FocusWidget.summary(seconds: 1500, sessions: 1) == "Today 25m · 1 session")
        #expect(FocusWidget.summary(seconds: 3900, sessions: 2) == "Today 1h 05m · 2 sessions")
    }
}
