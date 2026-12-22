# Claude Code: one-click setup and clickable alerts

Short design for 0.6.0, approved 2026-12-22.

## Why
Claude Code alerts are the feature Isola is shown off with, but turning them on means merging a block of JSON into
`~/.claude/settings.json` by hand. And when "Claude needs you" appears, clicking it only opens the island.

## Goals
- Settings → Widgets → Developer Activities → Claude Code gets one button: **Turn On**, **Turn Off** or **Update**.
- Nothing else in the settings file changes, and turning off removes exactly what Isola added.
- Clicking "Claude needs you" or "Claude finished" brings forward the app Claude runs in. So does clicking a
  session in the menu bar panel.

## Non-goals
- Finding the exact tab or window, or answering Claude from the notch.
- Opening an app that isn't running.
- The zsh snippet and other coding tools. Both stay as they are.
- Showing the feature in the first-run guide.

## Approaches considered
Setup:
1. **Edit the settings file through JavaScriptCore (picked).** JSON.parse and JSON.stringify keep the order of the
   keys and write the two-space format. Tried on a real file: adding and removing the hooks gave back the same text.
2. JSONSerialization. No extra framework, but it shuffles or sorts every key in someone's settings.
3. A Claude Code plugin. Leaves the file alone, but needs the `claude` command, a marketplace and a second thing to
   update.

Which app to open:
1. **`__CFBundleIdentifier` from the hook's environment (picked).** macOS sets it for whatever an app starts. One
   value, and it covers terminals, editors and the Claude app.
2. Walk up the parent processes until one is an app. More code, and tmux breaks the chain.

## Design
**Setup**
- The state is read from the file each time the page opens. *On*: every event has Isola's current command.
  *Update*: some Isola hook is there but differs (older copy, or Isola was moved). *Off*: none.
- Isola's hooks are those whose whole command is Isola's (`/bin/zsh …isola-hook claude <state>`, any path). A command
  someone added their own steps to stays. Turn On removes Isola's hooks, then adds the current set. Turn Off removes
  them, and drops an event or `hooks` left empty. Other hooks, even in the same group, stay.
- The file's own indent and final newline are kept. Other hand-made spacing may be tidied, as Claude Code does when
  it saves the file. If JavaScript would lose something (a number too big for it, or a key that is
  there twice), nothing is written.
- Before each change the file is copied to `settings.json.before-isola` beside it, replacing the last copy.
  Permissions are kept, the write is atomic, and a symlinked file is changed where it really is.
- No `~/.claude` folder: the button is off, with "Claude Code isn't set up on this Mac."
- A file that isn't valid JSON, or whose `hooks` has an unexpected shape, is never written. The page says so.
- **Copy** stays, for people who keep their settings elsewhere.

**Clicks**
- `isola-hook` adds `app=<bundle id>` to the claude URL. It ships inside Isola, so people who already pasted the
  hooks get this without doing anything.
- Isola remembers the app per session. A click only brings forward an app that is already running, and a URL alone
  never does: the click is needed.
- While an alert with a known app is showing, resting the pointer on it doesn't open the island, or the click would
  come too late (the island opens after 0.15 s by default). A click opens the app and clears the alert. After that,
  hovering works as before.
- With no known app, or one that has quit, clicking opens the island as today.

**Text**: README, `docs/claude-code-notch.html` and the app's own help lose the "merge" steps. The site changes only
with the release.

## Checks
- Tests: add, remove, update, other hooks kept, key order kept, empty and missing file, broken JSON, odd `hooks`,
  symlink, permissions, backup; URL parsing with and without `app`; hover held only for a clickable alert.
- By hand: turn on with a real settings file, then a real alert from Terminal, VS Code and the Claude app.
