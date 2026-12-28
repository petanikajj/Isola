import Foundation
import JavaScriptCore

/// Adds and removes Isola's hooks in the settings file of Claude Code, Codex or Gemini CLI, leaving everything else as
/// it was. Copilot CLI reads every file in a folder, so there Isola has a file of its own.
nonisolated enum ClaudeHooks {
    enum Status: Equatable { case notSetUp, off, on, outdated, unreadable }

    enum Problem: LocalizedError, Equatable {
        case unreadable, notSaved

        var errorDescription: String? {
            switch self {
            case .unreadable: "Isola can't safely change this file. Copy the hooks and add them yourself."
            case .notSaved: "The settings file couldn't be saved."
            }
        }
    }

    static func url(for agent: CodingAgent) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: agent.hooksPath)
    }

    // MARK: A file of Isola's own (Copilot: ~/.copilot/hooks/isola.json)

    static func ownFileStatus(of url: URL, snippet: String) -> Status {
        guard isFolder(url.deletingLastPathComponent().deletingLastPathComponent()) else { return .notSetUp }
        do {
            guard let data = try contents(of: url) else { return .off }
            return data == Data(snippet.utf8) ? .on : .outdated
        } catch {
            return .unreadable
        }
    }

    static func writeOwnFile(_ url: URL, snippet: String) throws {
        guard isFolder(url.deletingLastPathComponent().deletingLastPathComponent()),
              (try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
        else { throw Problem.notSaved }
        try save(Data(snippet.utf8), to: url, permissions: 0o600)
    }

    static func removeOwnFile(_ url: URL) throws {
        guard unlink(url.path) == 0 || errno == ENOENT else { throw Problem.notSaved }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    // MARK: A settings file shared with the user

    static func status(of url: URL, snippet: String) -> Status {
        guard isFolder(url.deletingLastPathComponent()) else { return .notSetUp }
        do {
            guard let data = try contents(of: url.resolvingSymlinksInPath()) else { return .off }
            guard let text = String(data: data, encoding: .utf8), let result = run(text, snippet: snippet)
            else { return .unreadable }
            return result.state
        } catch {
            return .unreadable
        }
    }

    /// Also updates an older setup.
    static func turnOn(_ url: URL, snippet: String) throws { try change(url, snippet: snippet) }

    static func turnOff(_ url: URL) throws { try change(url, snippet: nil) }

    /// Pure core. nil: not valid JSON, an unexpected shape, or something rewriting it would lose.
    static func edited(_ text: String, snippet: String?) -> String? { run(text, snippet: snippet)?.text }

    // MARK: Editing

    /// JavaScript, not JSONSerialization: JSON.parse and JSON.stringify keep the order of the keys.
    private static let script = #"""
    (function (text, snippet) {
        const object = v => v !== null && typeof v === 'object' && !Array.isArray(v);
        // The whole command: one that someone added their own steps to isn't ours to delete.
        const ours = h => h && typeof h.command === 'string'
            && /^\/bin\/zsh\s.*isola-hook['"]?\s+(claude|codex|gemini|copilot)\s+\w+\s*$/.test(h.command);
        const d = text.trim() ? JSON.parse(text) : {};
        const plain = JSON.stringify(d);
        if (!object(d) || ('hooks' in d && !object(d.hooks))) return null;
        const found = [];
        let removed = false;
        for (const [event, groups] of Object.entries(d.hooks || {})) {
            if (!Array.isArray(groups)) return null;
            const kept = [];
            for (const group of groups) {
                if (!object(group) || ('hooks' in group && !Array.isArray(group.hooks))) return null;
                const all = group.hooks || [];
                const others = all.filter(h => !ours(h));
                for (const h of all.filter(ours)) found.push(JSON.stringify([event, group.matcher || '', h.command]));
                if (others.length < all.length) {
                    removed = true;
                    group.hooks = others;
                    if (!others.length) continue;
                }
                kept.push(group);
            }
            if (kept.length || !groups.length) d.hooks[event] = kept;
            else delete d.hooks[event];
        }
        if (removed && !Object.keys(d.hooks).length) delete d.hooks;

        const added = snippet === null ? {} : JSON.parse(snippet).hooks;
        const wanted = [];
        for (const [event, groups] of Object.entries(added))
            for (const group of groups)
                for (const h of group.hooks) wanted.push(JSON.stringify([event, group.matcher || '', h.command]));
        const state = !found.length ? 'off'
            : JSON.stringify(found.sort()) === JSON.stringify(wanted.sort()) ? 'on' : 'outdated';
        const same = snippet === null ? !removed : state === 'on';   // nothing to do

        for (const [event, groups] of Object.entries(added)) {
            d.hooks = d.hooks || {};
            d.hooks[event] = (d.hooks[event] || []).concat(groups);
        }
        const indent = (text.match(/^([ \t]+)"/m) || [null, '  '])[1];
        const newline = (text.match(/\r?\n$/) || [''])[0];
        return { text: JSON.stringify(d, null, indent) + newline, plain, state, same };
    })
    """#

    /// `state` describes the text as it came in, `text` is how it should be.
    private static func run(_ text: String, snippet: String?) -> (text: String, state: Status)? {
        guard let context = JSContext(), let function = context.evaluateScript(script),
              let result = function.call(withArguments: [text, snippet as Any? ?? NSNull()]),
              context.exception == nil, result.isObject,
              let new = result.forProperty("text").toString(),
              // Catches what JavaScript would lose: very large numbers, and the first of two equal keys (Foundation
              // keeps that one, JavaScript the last).
              let before = values(text), let after = values(result.forProperty("plain").toString()), before.isEqual(after)
        else { return nil }
        let state: Status = switch result.forProperty("state").toString() {
        case "on": .on
        case "outdated": .outdated
        default: .off
        }
        // With nothing to do, the text goes back untouched, so its spacing isn't tidied for no reason.
        return (result.forProperty("same").toBool() ? text : new, state)
    }

    private static func values(_ text: String) -> NSDictionary? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary
    }

    // MARK: Files

    /// nil only when nothing is there. A file that can't be read throws, so it is never mistaken for an empty one.
    private static func contents(of file: URL) throws -> Data? {
        guard (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil else { return nil }
        do { return try Data(contentsOf: file) } catch { throw Problem.unreadable }
    }

    private static func change(_ url: URL, snippet: String?) throws {
        let file = url.resolvingSymlinksInPath()   // change the real file, so a link stays a link
        let old = try contents(of: file)
        if old == nil, snippet == nil { return }
        guard let text = String(data: old ?? Data(), encoding: .utf8), let new = edited(text, snippet: snippet)
        else { throw Problem.unreadable }
        guard new != text else { return }
        var permissions = 0o600
        if let old {
            guard let mode = try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            else { throw Problem.notSaved }
            permissions = mode
            try save(old, to: file.appendingPathExtension("before-isola"), permissions: permissions)
        }
        try save(Data(new.utf8), to: file, permissions: permissions)
    }

    /// A temporary file, then rename: never half written, and never briefly readable by others.
    private static func save(_ data: Data, to file: URL, permissions: Int) throws {
        let temporary = file.deletingLastPathComponent().appending(path: ".isola-\(UUID().uuidString)").path
        // Not FileManager.createFile: that sets the permissions only after writing.
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Problem.notSaved }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard (try? handle.write(contentsOf: data)) != nil, fchmod(descriptor, mode_t(permissions)) == 0,
              (try? handle.close()) != nil, rename(temporary, file.path) == 0 else {
            unlink(temporary)
            throw Problem.notSaved
        }
    }
}
