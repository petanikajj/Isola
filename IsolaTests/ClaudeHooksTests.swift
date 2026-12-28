import Testing
import Foundation
@testable import Isola

/// Every file here lives in its own temporary folder, never the real ~/.claude.
@MainActor
final class ClaudeHooksTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { folder.appending(path: "settings.json") }
    private var backup: URL { folder.appending(path: "settings.json.before-isola") }
    private let snippet = DevActivities.claudeHooksSnippet(scriptPath: "/Applications/Isola.app/Contents/Resources/isola-hook")

    private let original = #"""
    {
      "theme": "dark",
      "model": "opus",
      "env": {
        "PATH_EXTRA": "/usr/local/bin",
        "NAME": "Žluťoučký 🐴"
      },
      "hooks": {
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "say done"
              }
            ]
          }
        ]
      },
      "alwaysThinkingEnabled": true
    }

    """#

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, to url: URL? = nil) throws { try Data(text.utf8).write(to: url ?? file) }
    private func read(_ url: URL? = nil) throws -> String { String(decoding: try Data(contentsOf: url ?? file), as: UTF8.self) }
    private var status: ClaudeHooks.Status { ClaudeHooks.status(of: file, snippet: snippet) }
    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }
    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    private func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

    @Test func addsToEmptyText() throws {
        for text in ["", "  \n", "{}"] {
            let result = try #require(ClaudeHooks.edited(text, snippet: snippet))
            #expect(count("claude done", in: result) == 1)
            #expect(result.contains("permission_prompt"))
        }
    }

    @Test(arguments: [nil, "{}"]) func addsToMissingFileAndEmptyObject(_ text: String?) throws {
        if let text { try write(text) }
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(status == .on)
        #expect(try mode(file) == (text == nil ? 0o600 : mode(backup)))
        #expect(try names() == (text == nil ? ["settings.json"] : ["settings.json", "settings.json.before-isola"]))
    }

    @Test(arguments: ["  ", "    ", "\t"], [true, false])
    func addThenRemoveGivesBackTheSameBytes(_ indent: String, _ newline: Bool) throws {
        var text = original.replacingOccurrences(of: "  ", with: indent)
        if !newline { text = String(text.dropLast()) }
        try write(text)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(status == .on)
        #expect(try read().contains("say done"))
        try ClaudeHooks.turnOff(file)
        #expect(try Data(contentsOf: file) == Data(text.utf8))
    }

    @Test func keepsAnotherHookInTheSameGroup() throws {
        let text = #"""
        {"hooks": {"Stop": [{"matcher": "x", "hooks": [
          {"type": "command", "command": "say done"},
          {"type": "command", "command": "/bin/zsh '/old/isola-hook' claude done"}]}]}}
        """#
        let result = try #require(ClaudeHooks.edited(text, snippet: nil))
        #expect(result.contains("say done"))
        #expect(result.contains("\"matcher\""))
        #expect(!result.contains("isola-hook"))
    }

    @Test func leavesAFileWithoutIsolaAlone() throws {
        let text = #"{"hooks": {"Stop": []},   "a": [1]}"#
        try write(text)
        try ClaudeHooks.turnOff(file)
        #expect(try read() == text)
        #expect(try names() == ["settings.json"])
    }

    @Test func replacesAnOldPath() throws {
        let old = DevActivities.claudeHooksSnippet(scriptPath: "/old/Isola.app/Contents/Resources/isola-hook")
        try write(original)
        try ClaudeHooks.turnOn(file, snippet: old)
        #expect(status == .outdated)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(status == .on)
        #expect(try !read().contains("/old/"))
        #expect(try count("claude done", in: read()) == 1)
    }

    @Test func aDoubledHookIsOutdated() throws {
        let one = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/bin/zsh isola-hook claude done"}]}]}}"#
        let group = #"{"hooks":[{"type":"command","command":"/bin/zsh isola-hook claude done"}]}"#
        try write(#"{"hooks":{"Stop":[\#(group),\#(group)]}}"#)
        #expect(ClaudeHooks.status(of: file, snippet: one) == .outdated)
    }

    @Test func turningOnTwiceChangesNothing() throws {
        try write(original)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        let first = try read()
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(try read() == first)
        #expect(try read(backup) == original)
    }

    @Test func reportsEveryStatus() throws {
        let missing = folder.appending(path: "none/settings.json")
        #expect(ClaudeHooks.status(of: missing, snippet: snippet) == .notSetUp)
        #expect(throws: ClaudeHooks.Problem.notSaved) { try ClaudeHooks.turnOn(missing, snippet: snippet) }
        #expect(!FileManager.default.fileExists(atPath: missing.deletingLastPathComponent().path))
        #expect(status == .off)
        try write("{}")
        #expect(status == .off)
        try write("nope")
        #expect(status == .unreadable)
        try ClaudeHooks.turnOff(missing)
    }

    @Test(arguments: [
        #"{"a": 1,}"#, "{\n  // note\n  \"a\": 1\n}", "[]", "null", #"{"hooks": []}"#, #"{"hooks": null}"#,
        #"{"hooks": {"Stop": {}}}"#, #"{"hooks": {"Stop": [1]}}"#, #"{"a": 12345678901234567890}"#,
        // The same key twice: rewriting would silently drop one of them.
        #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}, "hooks": {}}"#,
        #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}], "Stop": []}}"#,
    ])
    func refusesAndLeavesTheFile(_ text: String) throws {
        try write(text)
        #expect(status == .unreadable)
        #expect(throws: ClaudeHooks.Problem.unreadable) { try ClaudeHooks.turnOn(file, snippet: snippet) }
        #expect(throws: ClaudeHooks.Problem.unreadable) { try ClaudeHooks.turnOff(file) }
        #expect(try Data(contentsOf: file) == Data(text.utf8))
        #expect(try names() == ["settings.json"])
    }

    @Test func neverTreatsAnUnreadableFileAsEmpty() throws {
        let bytes = Data([0x7B, 0xFF, 0x7D])
        try bytes.write(to: file)
        #expect(throws: ClaudeHooks.Problem.unreadable) { try ClaudeHooks.turnOn(file, snippet: snippet) }
        #expect(try Data(contentsOf: file) == bytes)

        try write(original)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(status == .unreadable)
        #expect(throws: ClaudeHooks.Problem.unreadable) { try ClaudeHooks.turnOn(file, snippet: snippet) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try read() == original)
        #expect(try names() == ["settings.json"])
    }

    /// Someone's own command that also runs the hook isn't Isola's to delete.
    @Test(arguments: ["/bin/zsh '/x/isola-hook' claude done; afplay x.aiff", "say hi; /bin/zsh '/x/isola-hook' claude done"])
    func leavesACustomisedCommandAlone(_ command: String) throws {
        let text = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\#(command)"}]}]}}"#
        #expect(ClaudeHooks.edited(text, snippet: nil) == text)
        #expect(try #require(ClaudeHooks.edited(text, snippet: snippet)).contains(command))
    }

    @Test func changesTheTargetOfASymlink() throws {
        let target = folder.appending(path: "real.json")
        try write(original, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
        #expect(try read(target).contains("claude done"))
        #expect(try read(folder.appending(path: "real.json.before-isola")) == original)
        #expect(try names() == ["real.json", "real.json.before-isola", "settings.json"])
    }

    @Test(arguments: [0o600, 0o644, 0o664]) func keepsPermissionsAndTheOldBytes(_ permissions: Int) throws {
        try write(original)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        try write("an earlier copy", to: backup)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(try mode(file) == permissions)
        #expect(try mode(backup) == permissions)
        #expect(try Data(contentsOf: backup) == Data(original.utf8))
    }

    @Test(arguments: [CodingAgent.codex, .gemini]) func otherAssistantsUseTheSameEditor(_ agent: CodingAgent) throws {
        let snippet = DevActivities.hooksSnippet(agent, scriptPath: "/Applications/Isola.app/Contents/Resources/isola-hook")
        try write(original)
        try ClaudeHooks.turnOn(file, snippet: snippet)
        #expect(ClaudeHooks.status(of: file, snippet: snippet) == .on)
        #expect(try read().contains("\(agent.rawValue) waiting"))
        #expect(try read().contains("say done"))
        try ClaudeHooks.turnOff(file)
        #expect(try read() == original)
    }

    @Test func copilotGetsItsOwnFile() throws {
        let snippet = DevActivities.hooksSnippet(.copilot, scriptPath: "/x/isola-hook")
        let url = folder.appending(path: ".copilot/hooks/isola.json")
        var status: ClaudeHooks.Status { ClaudeHooks.ownFileStatus(of: url, snippet: snippet) }
        #expect(status == .notSetUp)
        #expect(throws: ClaudeHooks.Problem.notSaved) { try ClaudeHooks.writeOwnFile(url, snippet: snippet) }
        #expect(try names().isEmpty)
        try FileManager.default.createDirectory(at: folder.appending(path: ".copilot"), withIntermediateDirectories: true)
        #expect(status == .off)
        try ClaudeHooks.writeOwnFile(url, snippet: "{}")
        #expect(status == .outdated)
        try ClaudeHooks.writeOwnFile(url, snippet: snippet)
        #expect(status == .on)
        #expect(try mode(url) == 0o600)
        try ClaudeHooks.removeOwnFile(url)
        #expect(status == .off)
        try ClaudeHooks.removeOwnFile(url)   // already gone
    }

    @Test func leavesNonAsciiAndSlashesUnescaped() throws {
        let result = try #require(ClaudeHooks.edited(original, snippet: snippet))
        #expect(result.contains("Žluťoučký 🐴"))
        #expect(result.contains("\"/usr/local/bin\""))
    }
}
