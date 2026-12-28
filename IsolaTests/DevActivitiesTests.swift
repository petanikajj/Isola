import Foundation
import AppKit
import Testing
@testable import Isola

struct DevActivitiesTests {
    @Test func parsesClaudeAndCommand() {
        #expect(DevActivities.parse(URL(string: "isola://claude?state=waiting&project=My%20App")!)
            == .claude(state: .waiting, project: "My App"))
        #expect(DevActivities.parse(URL(string: "isola://claude?state=done")!) == .claude(state: .done, project: "Claude Code"))
        #expect(DevActivities.parse(URL(string: "isola://claude?state=done&project=a&session=s1")!)
            == .claude(state: .done, project: "a", session: "s1"))
        #expect(DevActivities.parse(URL(string: "isola://command?exit=1&seconds=75&cmd=make%20test")!)
            == .command(exit: 1, seconds: 75, cmd: "make test"))
    }

    @Test func rejectsInvalid() {
        for bad in ["isola://claude?state=exploding", "isola://claude", "isola://shell?cmd=rm", "other://claude?state=done",
                    "isola://command?exit=x&seconds=3", "isola://command?exit=0&seconds=-3", "isola://command?exit=0"] {
            #expect(DevActivities.parse(URL(string: bad)!) == nil, "\(bad)")
        }
    }

    @Test func parsesApp() {
        func parse(_ query: String) -> DevEvent? { DevActivities.parse(URL(string: "isola://claude?state=done\(query)")!) }
        #expect(parse("&app=com.apple.Terminal") == .claude(state: .done, project: "Claude Code", app: "com.apple.Terminal"))
        for query in ["", "&app=", "&app=a/b", "&app=a%20b", "&app=x;y"] {
            #expect(parse(query) == .claude(state: .done, project: "Claude Code"), "\(query)")
        }
    }

    @Test func capsLongStrings() {
        let long = String(repeating: "a", count: 500)
        guard case let .claude(_, project, _, _, _)? = DevActivities.parse(URL(string: "isola://claude?state=done&project=\(long)")!) else {
            Issue.record("not parsed"); return
        }
        #expect(project.count == 200)
    }

    private func run(_ id: Int, _ status: String, _ conclusion: String? = nil) -> CIRun {
        CIRun(id: id, repo: "o/r", status: status, conclusion: conclusion, workflow: "CI", url: "https://x")
    }

    @Test func finishedTransitions() {
        let previous = [1: "in_progress", 2: "completed", 3: "queued"]
        let runs = [run(1, "completed", "success"), run(2, "completed", "failure"), run(3, "in_progress"), run(4, "completed", "success")]
        // 4 started and finished between polls; 2 was already completed.
        #expect(DevActivities.finished(previous: previous, runs: runs).map(\.id) == [1, 4])
        #expect(DevActivities.finished(previous: nil, runs: runs).isEmpty)   // first poll only seeds
        #expect(DevActivities.finished(previous: [:], runs: runs).map(\.id) == [1, 2, 4])   // a repo without runs got its first ones
    }

    @Test func tokenRequiredWhenGiven() {
        let url = URL(string: "isola://claude?state=done&token=abc")!
        #expect(DevActivities.parse(url, token: "abc") == .claude(state: .done, project: "Claude Code"))
        #expect(DevActivities.parse(url, token: "xyz") == nil)
        #expect(DevActivities.parse(URL(string: "isola://claude?state=done")!, token: "abc") == nil)
    }

    @Test func appHelperPortsAreSkipped() {
        #expect(DevActivities.isDevProcess(name: "Python", path: "/Library/Frameworks/Python.framework/Resources/Python.app/Contents/MacOS/Python"))
        #expect(DevActivities.isDevProcess(name: "my-server", path: "/Users/me/proj/.build/debug/my-server"))
        #expect(!DevActivities.isDevProcess(name: "Spotify", path: "/Applications/Spotify.app/Contents/MacOS/Spotify"))
        // Runtime names match exactly or with a version/variant suffix, never as a bare prefix.
        for name in ["go", "node", "python3.12", "node-gyp", "java@17", "com.docker.backend"] {
            #expect(DevActivities.isDevProcess(name: name, path: "/Applications/X.app/Contents/MacOS/x"), "\(name)")
        }
        for name in ["gopls", "google-chrome-helper", "nodemon", "bunny"] {
            #expect(!DevActivities.isDevProcess(name: name, path: "/Applications/X.app/Contents/MacOS/x"), "\(name)")
        }
        let ports = DevActivities.parsePorts("p1\ncSpotify\nn*:7768\np2\ncnode\nn*:3000") { $0 == 1 ? "/Applications/Spotify.app/Contents/MacOS/Spotify" : "/usr/local/bin/node" }
        #expect(ports.map(\.port) == [3000])
    }

    @Test func repoValidation() {
        #expect(DevActivities.isValidRepo("apple/swift.org-x_1"))
        for bad in ["apple", "a/b/c", "a/ b", "a/;ls", "/b", "a/"] {
            #expect(!DevActivities.isValidRepo(bad), "\(bad)")
        }
    }

    @Test func parsesPorts() {
        let sample = """
        p412
        cControlCenter
        n*:7000
        n*:5000
        p901
        cnode
        n*:3000
        n[::1]:5173
        p902
        cnode
        n127.0.0.1:3000
        n[::1]:3000
        p1500
        cgo\\x20server
        n127.0.0.1:8080
        p77
        cIsola
        n127.0.0.1:9999
        p88
        ccom.apple.WebKit.Networking
        n127.0.0.1:4000
        p99
        cpostgres
        n127.0.0.1:5432
        p100
        cweird
        n*:60000
        n*:80
        """
        let ports = DevActivities.parsePorts(sample)
        #expect(ports.map(\.port) == [3000, 5173, 5432, 8080])
        #expect(ports.map(\.process) == ["node", "node", "postgres", "go server"])
        #expect(ports.map(\.pid) == [901, 901, 99, 1500])   // 3000: the first process that listens on it
        #expect(!ListeningPort(port: 80, process: "com.docker.backend", pid: 5).canStop && ports[0].canStop)
        let named = DevActivities.parsePorts("p7\ncnode\nn*:3000") { _ in nil } directory: { _ in NSHomeDirectory() + "/Developer/my-app" }
        #expect(named.first?.project == "my-app")
        #expect(DevActivities.projectName("/opt/homebrew/var") == nil && DevActivities.projectName(NSHomeDirectory()) == nil)
    }

    @Test func snippets() {
        let path = "/Applications/Isola.app/Contents/Resources/isola-hook"
        let json = DevActivities.claudeHooksSnippet(scriptPath: path)
        for event in ["UserPromptSubmit", "Notification", "Stop"] { #expect(json.contains(event)) }
        #expect(json.contains(path))
        #expect(json.contains("claude working") && json.contains("claude waiting") && json.contains("claude done"))
        #expect((try? JSONSerialization.jsonObject(with: Data(json.utf8))) != nil)
        let zsh = DevActivities.zshSnippet(scriptPath: path)
        #expect(zsh.contains(path) && zsh.contains("add-zsh-hook preexec") && zsh.contains("add-zsh-hook precmd"))
    }

    @Test func otherAssistants() throws {
        for agent in CodingAgent.allCases {
            #expect(DevActivities.parse(URL(string: "isola://\(agent.rawValue)?state=done")!)
                == .claude(state: .done, project: agent.product, agent: agent))
            #expect(NSImage(systemSymbolName: agent.symbol, accessibilityDescription: nil) != nil)
        }
        func events(_ agent: CodingAgent) throws -> (root: [String: Any], hooks: [String: [[String: Any]]]) {
            let json = DevActivities.hooksSnippet(agent, scriptPath: "/x/isola-hook")
            let root = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return (root, try #require(root["hooks"] as? [String: [[String: Any]]]))
        }
        #expect(Set(try events(.codex).hooks.keys) == ["UserPromptSubmit", "PostToolUse", "PermissionRequest", "Stop", "Interrupt", "SessionEnd"])
        #expect(Set(try events(.gemini).hooks.keys) == ["BeforeAgent", "AfterTool", "Notification", "AfterAgent", "SessionEnd"])
        let copilot = try events(.copilot)
        #expect(copilot.root["version"] as? Int == 1)
        #expect(copilot.hooks["agentStop"]?.first?["command"] as? String == "/bin/zsh '/x/isola-hook' copilot done")
        #expect(copilot.hooks["notification"]?.first?["matcher"] as? String == "permission_prompt|elicitation_dialog")
        #expect(DevActivities.hooksSnippet(.claude, scriptPath: "/x") == DevActivities.claudeHooksSnippet(scriptPath: "/x"))
    }

    @Test func durations() {
        #expect(DevActivities.durationText(45) == "45s")
        #expect(DevActivities.durationText(133) == "2m 13s")
        #expect(DevActivities.durationText(3720) == "1h 2m")
        #expect([30, 300, 7200, 200_000].map(DevActivities.ageText) == ["now", "5m", "2h", "2d"])
    }
}
