import AppKit
import Darwin
import Observation

/// A coding assistant whose hooks report to Isola. The raw value is the hook script's argument and the URL's host.
nonisolated enum CodingAgent: String, CaseIterable {
    case claude, codex, gemini, copilot

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .copilot: "Copilot"
        }
    }

    var product: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .copilot: "Copilot CLI"
        }
    }

    /// Built from their docs, not yet tried with the real tools.
    var isBeta: Bool { self != .claude }

    /// Plain symbols, not the companies' logos.
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "curlybraces"
        case .gemini: "diamond.fill"
        case .copilot: "airplane"
        }
    }

    /// Where its hooks go, from the home folder.
    var hooksPath: String {
        switch self {
        case .claude: ".claude/settings.json"
        case .codex: ".codex/hooks.json"
        case .gemini: ".gemini/settings.json"
        case .copilot: ".copilot/hooks/isola.json"
        }
    }
}

/// A Claude Code, Codex, Gemini CLI or Copilot CLI session.
struct ClaudeSession: Identifiable, Equatable {
    /// `idle` and `ended` only arrive from the hook (a minute without input, a closed session); idle ends up as `done`.
    enum State: String { case working, waiting, done, idle, ended }
    /// Claude's session id; the project from an older hook that doesn't send one.
    let id: String
    let project: String
    var state: State
    /// When the current turn started: kept while Claude works or waits for an answer.
    var started: Date
    var updated: Date
    /// Bundle id of the app Claude runs in.
    var app: String? = nil
    var agent = CodingAgent.claude
}

struct CommandResult: Equatable {
    let cmd: String
    let exitCode: Int
    let seconds: Int
    let date: Date
}

nonisolated struct CIRun: Identifiable, Equatable {
    let id: Int
    let repo: String
    let status: String
    let conclusion: String?
    let workflow: String
    let url: String
    var started: Date? = nil
    var updated: Date? = nil

    enum Outcome { case running, passed, failed, neutral }
    var outcome: Outcome {
        guard status == "completed" else { return .running }
        return switch conclusion {
        case "success": .passed
        case "cancelled", "skipped", "neutral", "stale": .neutral
        default: .failed
        }
    }
}

nonisolated struct ListeningPort: Identifiable, Equatable {
    let port: Int
    let process: String
    var pid: Int32 = 0
    /// The folder the server runs from, when it is a project in the home folder ("my-app").
    var project: String? = nil
    var id: Int { port }
    /// Docker's backend owns every container's port: stopping it would quit Docker, not the container.
    var canStop: Bool { pid > 0 && !process.lowercased().hasPrefix("docker") && !process.lowercased().hasPrefix("com.docker") }
}

enum DevEvent: Equatable {
    case claude(state: ClaudeSession.State, project: String, session: String? = nil, app: String? = nil,
                agent: CodingAgent = .claude)
    case command(exit: Int, seconds: Int, cmd: String)
}

/// Claude Code (and Codex, Gemini CLI, Copilot CLI) hooks, shell command timings (both arrive as isola:// URLs), GitHub Actions runs via `gh`,
/// and listening dev-server ports. URLs never trigger actions: a Claude URL only stores which app it runs in. Only a
/// click acts, by bringing that app forward or stopping a port's process.
@Observable final class DevActivities {
    private(set) var lastCommand: CommandResult?
    private(set) var ciRuns: [CIRun] = []
    /// Why there are no CI results, for the widget.
    private(set) var ghProblem: String?
    private(set) var ports: [ListeningPort] = []

    private var sessions: [ClaudeSession] = []
    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var ciTask: Task<Void, Never>?
    @ObservationIgnored private var ciRepos: [String] = []
    @ObservationIgnored private var portTask: Task<Void, Never>?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    private var enabled: Bool { preferences.isEnabled(.devActivities) }

    /// Most recent first, max 3, sessions older than 2 h dropped.
    var claude: [ClaudeSession] {
        let cutoff = Date.now.addingTimeInterval(-2 * 3600)
        return Array(sessions.filter { $0.updated > cutoff }.sorted { $0.updated > $1.updated }.prefix(3))
    }

    var hookScriptPath: String { Bundle.main.url(forResource: "isola-hook", withExtension: nil)?.path ?? "" }

    // MARK: URL events

    func handle(_ url: URL) {
        guard enabled, let token = Self.loadToken(), let event = Self.parse(url, token: token) else { return }
        apply(event)
    }

    func apply(_ event: DevEvent) {
        switch event {
        case let .claude(state, project, session, app, agent):
            let id = (agent == .claude ? "" : agent.rawValue + ".") + (session ?? project)
            if state == .ended {
                // Closed, cleared or resumed (which starts a new id): its row goes.
                sessions.removeAll { $0.id == id }
                return
            }
            if state == .idle {
                // An interrupted session sends no "done". Idle leaves a pending question alone.
                guard let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].state == .working else { return }
                sessions[i].state = .done
                return
            }
            let old = sessions.first { $0.id == id }
            let continues = state != .done && (old?.state == .working || old?.state == .waiting)
            let app = app ?? old?.app
            sessions.removeAll { $0.id == id }
            sessions.append(ClaudeSession(id: id, project: project, state: state,
                                          started: continues ? old!.started : .now, updated: .now, app: app, agent: agent))
            sessions = Array(sessions.sorted { $0.updated > $1.updated }.prefix(8))
            switch state {
            case .working, .idle, .ended: break
            case .waiting: post(agent, mark: .symbol("questionmark.circle.fill"), title: "\(agent.name) needs you", project: project, app: app, duration: 8)
            case .done: post(agent, mark: .check, title: "\(agent.name) finished", project: project, app: app, duration: 5)
            }
        case let .command(exit, seconds, cmd):
            lastCommand = CommandResult(cmd: cmd, exitCode: exit, seconds: seconds, date: .now)
            guard seconds >= 10 else { return }
            model.post(IslandActivity(
                id: "dev.command", priority: 25, duration: 5,
                kind: .message(symbol: "terminal.fill", title: exit == 0 ? "Command finished" : "Command failed (exit \(exit))",
                               subtitle: "\(cmd.prefix(30)) · \(Self.durationText(seconds))"),
                tint: .white, mark: exit == 0 ? .check : .cross))
        }
    }

    private func post(_ agent: CodingAgent, mark: PopupMark, title: String, project: String, app: String?, duration: TimeInterval) {
        model.post(IslandActivity(id: "dev.\(agent.rawValue)", priority: 30, duration: duration,
                                  kind: .message(symbol: agent.symbol, title: title, subtitle: project), tint: agent.tint, mark: mark,
                                  opens: app))
    }

    // MARK: Claude's app

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Only an app that is already running: false when there is none, or macOS refuses.
    @discardableResult static func bringForward(_ bundleID: String) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return false }
        return app.activate()
    }

    // MARK: Pure helpers

    /// `token`, when given, must match the URL's: any web page can open an isola:// link, but only local
    /// processes can read the token file, so a page can't fake "Claude needs you" with its own text.
    static func parse(_ url: URL, token: String? = nil) -> DevEvent? {
        guard url.scheme?.lowercased() == "isola",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = comps.host?.lowercased() else { return nil }
        func value(_ name: String) -> String? {
            comps.queryItems?.first { $0.name == name }?.value.map { String($0.prefix(200)) }
        }
        if let token, token.isEmpty || value("token") != token { return nil }   // an empty token file must not match "token="
        switch host {
        case "claude", "codex", "gemini", "copilot":
            guard let agent = CodingAgent(rawValue: host) else { return nil }
            guard let state = value("state").flatMap(ClaudeSession.State.init(rawValue:)) else { return nil }
            let project = value("project").flatMap { $0.isEmpty ? nil : $0 } ?? agent.product
            let app = value("app").flatMap { id in
                !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) } ? id : nil
            }
            return .claude(state: state, project: project, session: value("session").flatMap { $0.isEmpty ? nil : $0 }, app: app, agent: agent)
        case "command":
            guard let exit = value("exit").flatMap({ Int($0) }),
                  let seconds = value("seconds").flatMap({ Int($0) }), seconds >= 0 else { return nil }
            return .command(exit: exit, seconds: seconds, cmd: value("cmd") ?? "")
        default:
            return nil
        }
    }

    /// "45s", "2m 13s", "1h 2m".
    static func durationText(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
    }

    /// A CI run's age: "now", "5m", "3h", "2d".
    static func ageText(_ seconds: Int) -> String {
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }

    /// Runs that were known and unfinished last poll and are completed now.
    /// Also catches runs that started and finished between two polls (unseen id, already completed).
    /// `previous` is nil on a repo's first fetch, whose old runs must not alert.
    static func finished(previous: [Int: String]?, runs: [CIRun]) -> [CIRun] {
        guard let previous else { return [] }
        return runs.filter { run in
            run.status == "completed" && previous[run.id].map { $0 != "completed" } ?? true
        }
    }

    // MARK: Hook token

    static var tokenURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Isola/hook-token")
    }

    static func loadToken() -> String? {
        (try? String(contentsOf: tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Creates the 0600 token file the hook script reads, once.
    private static func ensureToken() {
        guard loadToken()?.isEmpty == false else {
            try? FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: tokenURL.path, contents: Data(UUID().uuidString.utf8),
                                           attributes: [.posixPermissions: 0o600])
            return
        }
    }

    static func isValidRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    private nonisolated static let runtimes = ["node", "python", "ruby", "java", "deno", "bun", "php", "go", "postgres",
                                               "mysqld", "redis", "mongod", "nginx", "httpd", "caddy", "dotnet",
                                               "beam.smp", "uvicorn", "gunicorn", "docker", "com.docker"]

    /// A dev server is a known runtime, or any command-line binary. Apps' own helper ports (Spotify, OneDrive,
    /// AirPlay…) run from inside an .app bundle and are skipped.
    nonisolated static func isDevProcess(name: String, path: String?) -> Bool {
        let lower = name.lowercased()
        // Exact, or followed by a version/variant ("python3.12", "node-gyp", "java@17"); a bare prefix would match "gopls" for "go".
        let match = runtimes.contains { runtime in
            guard lower.hasPrefix(runtime) else { return false }
            guard let next = lower.dropFirst(runtime.count).first else { return true }
            return "-.@".contains(next) || next.isASCII && next.isNumber
        }
        if match { return true }
        return !(path ?? "").contains(".app/")
    }

    /// Parses `lsof -nP +c 0 -iTCP -sTCP:LISTEN -Fpcn` (p = pid, c = command, n = address; one p/c per process,
    /// n per socket). `path` resolves a pid to its executable path.
    nonisolated static func parsePorts(_ output: String, path: (Int32) -> String? = { _ in nil },
                                       directory: (Int32) -> String? = { _ in nil }) -> [ListeningPort] {
        let ignored: Set<String> = ["ControlCenter", "rapportd", "sharingd", "AirPlayXPCHelper", "identityservicesd", "Isola"]
        var found: [Int: ListeningPort] = [:]
        var command = ""
        var pid: Int32 = 0
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let rest = line.dropFirst()
            switch tag {
            case "p": command = ""; pid = Int32(rest) ?? 0
            case "c": command = rest.replacingOccurrences(of: "\\x20", with: " ")
            case "n":
                guard !command.isEmpty, !ignored.contains(command), !command.hasPrefix("com.apple."),
                      isDevProcess(name: command, path: path(pid)),
                      let port = rest.split(separator: ":", omittingEmptySubsequences: false).last.flatMap({ Int($0) }),
                      (1024..<49152).contains(port), found[port] == nil else { continue }
                found[port] = ListeningPort(port: port, process: command, pid: pid, project: projectName(directory(pid)))
            default: break
            }
        }
        return found.values.sorted { $0.port < $1.port }
    }

    /// A working directory's name when it is inside the home folder; system folders ("/", Homebrew's var) say nothing.
    nonisolated static func projectName(_ directory: String?, home: String = NSHomeDirectory()) -> String? {
        guard let directory, directory.hasPrefix(home + "/") else { return nil }
        return (directory as NSString).lastPathComponent
    }

    static func claudeHooksSnippet(scriptPath: String) -> String {
        func entry(_ state: String) -> [[String: Any]] {
            [["hooks": [["type": "command", "command": "/bin/zsh \(shellQuote(scriptPath)) claude \(state)"]]]]
        }
        // Only the notifications that need an answer, and idle_prompt, which the hook turns into a quiet "done".
        var waiting = entry("waiting")
        waiting[0]["matcher"] = "permission_prompt|worker_permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input|idle_prompt"
        // PostToolUse (or …Failure) flips "needs you" back to working once a permission prompt is answered.
        let root: [String: Any] = ["hooks": ["UserPromptSubmit": entry("working"), "PostToolUse": entry("working"),
                                             "PostToolUseFailure": entry("working"), "Notification": waiting,
                                             "Stop": entry("done"), "SessionEnd": entry("ended")]]
        let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func hooksSnippet(_ agent: CodingAgent, scriptPath: String) -> String {
        // Codex: Interrupt has no "done" after it. Gemini and Copilot use names of their own.
        let events: [String: String]
        switch agent {
        case .claude: return claudeHooksSnippet(scriptPath: scriptPath)
        case .codex: events = ["UserPromptSubmit": "working", "PostToolUse": "working", "PermissionRequest": "waiting",
                               "Stop": "done", "Interrupt": "ended", "SessionEnd": "ended"]
        case .gemini: events = ["BeforeAgent": "working", "AfterTool": "working", "Notification": "waiting",
                                "AfterAgent": "done", "SessionEnd": "ended"]
        case .copilot: events = ["userPromptSubmitted": "working", "postToolUse": "working", "postToolUseFailure": "working",
                                 "notification": "waiting", "agentStop": "done", "sessionEnd": "ended"]
        }
        var hooks: [String: Any] = [:]
        for (event, state) in events {
            var hook = ["type": "command", "command": "/bin/zsh \(shellQuote(scriptPath)) \(agent.rawValue) \(state)"]
            if agent == .copilot {   // no groups; the matcher is on the hook itself
                if state == "waiting" { hook["matcher"] = "permission_prompt|elicitation_dialog" }
                hooks[event] = [hook]
            } else {
                hooks[event] = [["hooks": [hook]]]
            }
        }
        var root: [String: Any] = ["hooks": hooks]
        if agent == .copilot { root["version"] = 1 }
        let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func zshSnippet(scriptPath: String) -> String {
        """
        autoload -Uz add-zsh-hook
        _isola_preexec() { _isola_cmd="$1"; _isola_start=$SECONDS }
        _isola_precmd() {
          local code=$?
          [[ -n $_isola_start ]] || return
          local -i secs=$(( SECONDS - _isola_start ))
          if (( secs >= 10 )); then
            print -r -- "$_isola_cmd" | /bin/zsh \(shellQuote(scriptPath)) command $code $secs &!
          fi
          unset _isola_start _isola_cmd
        }
        add-zsh-hook preexec _isola_preexec
        add-zsh-hook precmd _isola_precmd
        """
    }

    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Lifecycle

    func start() {
        reconfigure()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = preferences.isEnabled(.devActivities)
            _ = preferences.devRepos
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.reconfigure()
                self?.observe()
            }
        }
    }

    private func reconfigure() {
        let repos = enabled ? preferences.devRepos.filter(Self.isValidRepo) : []
        if enabled { Self.ensureToken() } else { stopPortWatch() }
        guard repos != ciRepos else { return }
        ciRepos = repos
        ciTask?.cancel()
        ciTask = nil
        ciRuns = []
        ghProblem = nil
        guard !repos.isEmpty else { return }
        ciTask = Task { await pollCI(repos: repos) }
    }

    // MARK: CI

    private func pollCI(repos: [String]) async {
        var seen: [String: [Int: String]] = [:]
        while !Task.isCancelled {
            let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
                .first { FileManager.default.isExecutableFile(atPath: $0) }
            if let gh { await poll(repos, gh: gh, seen: &seen) } else { ghProblem = "Install GitHub CLI (gh)" }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    /// One round over the repos. A repo that can't be reached right now keeps its last result.
    func poll(_ repos: [String], gh: String, seen: inout [String: [Int: String]]) async {
        var latest: [CIRun] = []
        var done: [CIRun] = []
        var problem: String?
        for repo in repos {
            do {
                let runs = try await Task.detached(operation: { try Self.fetchRuns(gh: gh, repo: repo) }).value
                done += Self.finished(previous: seen[repo], runs: runs)
                seen[repo, default: [:]].merge(runs.map { ($0.id, $0.status) }) { $1 }
                if let first = runs.first { latest.append(first) }
            } catch {
                if (error as? FetchError)?.needsLogin == true {
                    problem = "Sign in with gh auth login"
                }
                if let old = ciRuns.first(where: { $0.repo == repo }) {
                    latest.append(old)
                } else if problem == nil {
                    problem = "Can't load CI from GitHub"
                }
            }
        }
        guard !Task.isCancelled else { return }
        ciRuns = latest
        ghProblem = problem
        if enabled, let popup = Self.ciPopup(done) { model.post(popup) }
    }

    /// One popup for everything that finished since the last poll (several would only cover each other); a failure wins.
    static func ciPopup(_ runs: [CIRun]) -> IslandActivity? {
        guard let run = runs.first(where: { $0.outcome == .failed }) ?? runs.first(where: { $0.outcome == .passed }) else { return nil }
        let ok = run.outcome == .passed
        let name = run.repo.split(separator: "/").last.map(String.init) ?? run.repo
        return IslandActivity(
            id: "dev.ci", priority: 25, duration: 6,
            kind: .message(symbol: "hammer.fill",
                           title: ok ? "CI passed" : "CI failed", subtitle: "\(name) · \(run.workflow)"),
            tint: .white, mark: ok ? .check : .cross)
    }

    private struct GHRun: Decodable {
        let databaseId: Int
        let status: String
        let conclusion: String?
        let workflowName: String
        let url: String
        let startedAt: Date?
        let updatedAt: Date?
    }

    nonisolated struct FetchError: Error { var needsLogin = false }

    private nonisolated static func fetchRuns(gh: String, repo: String) throws(FetchError) -> [CIRun] {
        let fields = "databaseId,status,conclusion,workflowName,url,startedAt,updatedAt"
        let (status, data) = run(gh, ["run", "list", "-R", repo, "-L", "20", "--json", fields], timeout: 20) ?? (-1, Data())
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard status == 0, let runs = try? decoder.decode([GHRun].self, from: data) else {
            throw FetchError(needsLogin: status == 4)   // gh's code for "not signed in"
        }
        return runs.map { CIRun(id: $0.databaseId, repo: repo, status: $0.status, conclusion: $0.conclusion,
                                workflow: $0.workflowName, url: $0.url, started: $0.startedAt, updated: $0.updatedAt) }
    }

    // MARK: Ports

    func startPortWatch() {
        guard portTask == nil, enabled else { return }
        portTask = Task {
            while !Task.isCancelled {
                let found = await Task.detached { () -> [ListeningPort]? in
                    guard let (status, data) = Self.run("/usr/sbin/lsof", ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN", "-Fpcn"], timeout: 5),
                          status == 0 else { return nil }
                    return Self.parsePorts(String(decoding: data, as: UTF8.self), path: Self.executablePath,
                                           directory: Self.workingDirectory)
                }.value
                if let found, found != ports { ports = found }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stopPortWatch() {
        portTask?.cancel()
        portTask = nil
    }

    /// SIGTERM to the listening process. A watcher that started it (npm, nodemon) may start it again.
    func stop(_ port: ListeningPort) {
        guard port.canStop, kill(port.pid, SIGTERM) == 0 else { return }
        ports.removeAll { $0.pid == port.pid }
    }

    func open(_ port: ListeningPort) {
        if let url = URL(string: "http://localhost:\(port.port)") { NSWorkspace.shared.open(url) }
    }

    private nonisolated static func executablePath(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)   // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    private nonisolated static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Blocking; call off-main. Returns the exit status and stdout, or nil if it couldn't be started.
    private nonisolated static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, data: Data)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let proc = process
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if proc.isRunning { proc.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // A timeout's SIGTERM is no exit status (15 only looks like one).
        return (process.terminationReason == .exit ? process.terminationStatus : -1, data)
    }
}
