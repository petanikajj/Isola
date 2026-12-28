# Isola

<p align="center">
  <img src="docs/screenshots/demo.gif" width="560" alt="The island open in the MacBook notch, skipping between two songs">
  <br>
  <b><a href="https://github.com/petanikajj/Isola/releases/latest">Download the latest release</a></b> · free · macOS 15+, Apple silicon · <a href="https://buymeacoffee.com/petanik">Buy me a coffee</a>
</p>

Isola is a native macOS "dynamic island" for the MacBook notch. It lives in the menu-bar-free space around the notch, expands on hover or click, and shows media, system HUDs and a file shelf. Calendar, reminders, system usage and the other widgets open from the Isola icon in the menu bar. Agent app: no Dock icon, no sandbox.

If Isola is useful to you, a ⭐ on GitHub helps other people find it.

Isola is free, and its source code is public. Anyone may use it, change it and share it, but nobody may sell it or charge for it. See [License](#license).

It can't be on the Mac App Store: Now Playing, the volume/brightness overlay and notification mirroring need private APIs and Accessibility, which the App Store sandbox forbids.

## Screenshots

<p align="center">
  <img src="docs/screenshots/now-playing.png" width="440" alt="The island open in the notch, playing a song with album art and controls">
  <br>
  <img src="docs/screenshots/volume.png" width="440" alt="The volume overlay in the notch">
</p>

<p align="center">
  <img src="docs/screenshots/menu-bar-panel.png" width="300" alt="The menu bar panel on its System tab: temperatures, memory, CPU and GPU, disk space, and Mac Care">
  <img src="docs/screenshots/settings.png" width="460" alt="Settings, General page">
</p>

<p align="center">
  <img src="docs/screenshots/welcome.png" width="360" alt="The first-run guide">
</p>

## Requirements

- macOS 15+ (Liquid Glass theme and some features need macOS 26+)
- A Mac with Apple silicon (M1 or later). On a MacBook with a notch the island sits in it; on other screens (or with the lid closed) it sits in the middle of the menu bar

That's all you need to run the download. Only building from source (below) needs Xcode 27 and XcodeGen (`brew install xcodegen`).

## Install

Download `Isola-<version>.zip` from the [latest release](https://github.com/petanikajj/Isola/releases/latest) and double-click it to unzip. Or, with [Homebrew](https://brew.sh):

```sh
brew trust petanikajj/isola
brew install --cask petanikajj/isola/isola
```

Homebrew only loads taps you trust, which is what the first line does.

Isola isn't notarized by Apple (that needs a paid developer account), so macOS stops it the first time you open it:

1. Move `Isola.app` to your Applications folder and open it. macOS says it can't check the app for malicious software; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to the message about Isola and click **Open Anyway**, then confirm.

After that Isola opens normally, and a short guide walks you through the basics and the permissions. When a new version is out, the menu bar panel and Settings → About link to it. A copy you build yourself (below) isn't stopped.

### Updating

From 0.4.1 on, Isola updates itself: when a new version is out, click **Install** in the menu bar panel or in Settings → About. Isola downloads it, checks its signature, replaces itself and reopens, with no **Open Anyway** this time. Updating from 0.4.0 or earlier is done by hand, once (0.4.0 looked for updates at an address that moved):

1. Quit Isola (menu bar icon → Quit Isola).
2. Unzip the new download and drag `Isola.app` into Applications, replacing the old one (with Homebrew: `brew upgrade --cask isola`).
3. Open it. macOS stops each new version once, so click **Open Anyway** again as above.

Your settings and permissions stay as they were.

### Uninstalling

1. If you set up Developer Activities, first click **Turn Off** next to Claude Code (Settings → Widgets, ⓘ next to Developer Activities) and remove Isola's lines from `~/.zshrc`. If your Claude settings are somewhere else, remove Isola's hooks there by hand. Otherwise your terminal shows an error after long commands once Isola is gone.
2. If **Open Isola when you log in** is on, turn it off in Settings → General.
3. Quit Isola (menu bar icon → Quit Isola) and drag `Isola.app` from Applications to the Trash.

That removes the app. To remove its data too, open Finder, choose **Go → Go to Folder…**, and move each of these to the Trash if it exists:

- `~/Library/Application Support/Isola` (clipboard history, focus stats, and the `Received` and `Models` folders: keep any files you want from those two first)
- `~/Library/Caches/app.isola.Isola`
- `~/Library/HTTPStorages/app.isola.Isola`
- `~/Library/Logs/Isola`

Then, in Terminal, remove its settings, its permissions and the Notch-to-Notch key. A "does not exist" or "could not be found" message just means there was nothing to remove.

```sh
defaults delete app.isola.Isola
tccutil reset All app.isola.Isola
security delete-generic-password -s app.isola.notchshare
```

## Build

Builds are ad-hoc signed by default. To sign with your own Apple team (so macOS keeps Accessibility and other permissions across rebuilds), copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and set your team ID; that file is git-ignored. A free Apple ID team works.

Quit Isola first (menu bar icon → Quit Isola), then:

```sh
xcodegen generate
xcodebuild -scheme Isola -configuration Release -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Isola.noindex build
ditto ~/Library/Developer/Xcode/DerivedData/Isola.noindex/Build/Products/Release/Isola.app /Applications/Isola.app
open /Applications/Isola.app
```

The `.noindex` build folder keeps Spotlight from listing the build next to the installed app. To make the zip for a GitHub release, run `scripts/release.sh`: it strips the build and signs it with a self-signed "Isola Release" certificate, so the download doesn't carry your certificate's email address or your user folder. Create that certificate once with `scripts/make-release-cert.sh` and back it up: every release must be signed with the same one, or users lose their permissions on update. If you use Launch at login, turn it off and on once in Settings → General after the first install so it opens the copy in Applications.

`release.sh` also writes `docs/appcast.xml`, which the app's Install button reads, signed with the Sparkle key in your keychain (made once with Sparkle's `generate_keys --account isola`; back it up with `generate_keys --account isola -x <file>`). Like the certificate, the key must never change, or installed copies refuse every update. To release: run `release.sh`, publish the zip as release `v<version>`, then commit and push the appcast.

## Test

```sh
xcodebuild -scheme Isola -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Isola.noindex test
```

## Permissions

Isola asks for each permission only when the feature that needs it is on. Grant them on the Permissions page of Settings, which shows live status.

- **Accessibility**: intercepts the volume and brightness keys to show the island overlay instead of the macOS one, and reads Caps Lock state.
- **Full Disk Access**: lets the Focus indicator read the current Focus mode from the system's Do Not Disturb database.
- **Bluetooth**: reads battery levels of connected Bluetooth headphones and devices.
- **Calendar** / **Reminders**: full access to show upcoming events and to list, complete and add reminders.
- **Location**: shows the weather where you are (on by default in Settings → Menu Bar; asked when you open the Weather tab). Pick a city instead to do without it.
- **Camera**: only while the Camera Mirror widget is visible.
- **Accessibility** also powers the experimental Notifications feature, which reads notification banners from the Notification Center UI, and Window Snapping, which moves and resizes other apps' windows.
- **System Audio Recording**: only with "Real audio visualizer" or App Volume on. Taps system audio to drive the visualizer with real levels, and taps single apps to change their volume. Without it, the bars are animated and App Volume can't change anything.
- **Automation (Finder)**: only when Mac Care removes something Isola may not move itself, such as an app from the App Store or an installer. Finder then asks for your admin password; Isola never sees it.

## Now Playing

Now Playing reads the current track from MediaRemote, a private macOS framework that newer macOS releases restrict to Apple's own apps. Isola works around this with `Isola/Resources/mediaremote.pl`, a small perl script run by `/usr/bin/perl`, which is still allowed to query MediaRemote. The script loads `libIsolaMediaRemote.dylib`, a bridge built from `MediaRemoteBridge/` as a separate target, and forwards track info and playback commands back to the app. The dylib is copied into `Isola.app/Contents/Resources` and is not linked, so the app binary has no private-framework dependency.

## Swipe gestures

Off by default (Settings → General). With two fingers on the island: down opens it, up closes it, left and right skip tracks. A mouse wheel does nothing.

## Downloads

Off by default (Settings → Island). Running Safari downloads show as a progress bar in the island, and the finished file goes on the Shelf unless you turn that off. The Shelf only keeps a reference: removing it there never touches the file. Isola follows the progress macOS publishes and doesn't read your Downloads folder; macOS may still ask for access to it. Other browsers aren't tested.

## Window snapping

Off by default (Settings → Island). Drag a window into the notch and the island shows five layouts: halves, two thirds and a third, thirds, quarters and full. Let go on a spot and the window fills that part of the screen; drag away to cancel. If there is room left, the island then lists your other open windows: click one to fill the next empty spot, or move away. A window that can't get small enough goes to the spot at its smallest size. Windows snap on the screen the island is on. Needs Accessibility. If a hard push into the notch opens Mission Control, turn off "Drag windows to top of screen to enter Mission Control" in System Settings → Desktop & Dock.

## Productivity widgets (Phase 2)

Now Playing and the File Shelf live in the island, music on the left by default (Settings → Island → Layout swaps them). Calendar, Reminders, Weather, Usage, Clipboard, Keep Awake, Camera Mirror, AI, Focus, Translate, Developer, Mac Care and App Volume open from the Isola menu bar icon: one panel whose tabs group what belongs together (Today: Calendar and Reminders; Assistant: AI and Translate; Tools: Keep Awake, Focus Coach and Camera Mirror; System: Usage and Mac Care; Sound: App Volume). Their alerts still appear in the island.

- **Calendar**: upcoming events (next 24 h), a Join button for meeting links within 15 minutes, and a notch alert 5 minutes before and at the start of an event.
- **Reminders**: tick off or add reminders.
- **Usage**: CPU and GPU temperature, memory, CPU and GPU load, and disk space, in the menu bar panel.
- **Clipboard History**: searchable, pinnable history of text, links, images and files. Concealed and password-manager copies are skipped. Off until you turn it on in Settings, where you also set its size and clear it.
- **Keep Awake**: stop the display from sleeping for 15 minutes, 1 hour, 2 hours or until turned off.
- **Camera Mirror**: live preview, camera on only while the widget is visible.
- **Mac Care**: a cleaning mode that blanks the screen and locks the keyboard (press Esc five times to leave), an app uninstaller and a cleanup of caches, logs and leftovers. Everything goes to the Trash, and only after you confirm the list.
- **App Volume** (off by default): a volume slider and mute button for each app playing sound. An app at 100% is left alone; below that, macOS mutes the app and Isola plays its sound at the level you chose. Levels last until the app quits. Needs System Audio Recording.
- **Notifications** (experimental): mirrors banners in the island via Accessibility; may break with macOS updates.

## Menu bar (Phase 3)

Each item below can also be its own menu bar entry with a compact popover. None are shown by default, since the System and Weather tabs in the Isola panel cover them; add them in Settings > Menu Bar. Nothing polls unless a menu bar item, an open tab or an island alert needs it, and offline the last data stays on screen, marked stale.

- **System stats**: CPU, memory, GPU, network speed, temperature and free disk space.
- **Weather**: current conditions and forecast where you are or for a city you pick (Open-Meteo).
- **Sports**: live scores and schedules for chosen leagues, with your favorite teams highlighted (ESPN).
- **Stocks & Crypto**: a watchlist of Yahoo Finance symbols such as AAPL, ^GSPC or BTC-USD (Yahoo Finance). If a refresh fails, the last data is kept and marked stale.
- **Island alerts**: a CPU-hungry app, high memory pressure, low disk, a hot Mac, rain soon, a favorite team scoring and 5% price moves can appear in the island. Each can be switched off.

Privacy: no accounts or API keys. The only personal data sent is a place: the coordinates of your location (rounded to about 1 km, and sent to Apple to look up its name) or of the city you chose, to Open-Meteo. City search sends the text you type to Open-Meteo's geocoder; sports and stock requests contain only league paths and symbols.

On MacBooks with a notch, macOS hides menu bar items that don't fit beside the notch, so keep the list short.

## Unique features (Phase 4)

All opt-in and off by default; nothing listens, polls or asks for permissions until switched on.

- **On-device AI** (macOS 26+): ask a question or summarize text with Apple's on-device model. Select text and press **⌃⌥A**.
- **Translate & Define**: select text and press **⌃⌥D**. Translation (Apple Translation) and dictionary lookups run on-device. Choose the target language in Settings. Needs Accessibility to read the selection.
- **Focus Coach**: focus and break sessions with a progress ring, a "Focus done" / "Break over" alert, and a nudge after a minute in a distracting app you listed. Today's focus time is shown.
- **Notch-to-Notch sharing**: send files from the Shelf to your other Macs. Macs find each other over Bonjour and connect with TLS using a pre-shared key: generate a key on one Mac, paste it into "Use Key" on the others. Received files land in the shelf. macOS asks for Local Network access.
- **Developer activities**: Claude Code, Codex, Gemini CLI and Copilot CLI (working / needs you / finished), long terminal commands (over 10 s), GitHub Actions results for repos you list (via the `gh` CLI you are signed in to), and local listening ports. Clicking one of their alerts, or a session in the menu bar panel, brings forward the app it runs in, if it is still open.

### Developer setup

Open Settings → Widgets, click ⓘ next to Developer Activities:

1. **Claude Code hooks**: click **Turn On** next to Claude Code. This changes only Isola's part of `~/.claude/settings.json` and keeps the old version beside it as `settings.json.before-isola`. Running Claude Code sessions normally pick the change up without a restart. If you keep your Claude settings somewhere else (`CLAUDE_CONFIG_DIR`), click **Copy** and merge the snippet into the `hooks` section by hand.
2. **Codex, Gemini CLI and Copilot CLI hooks** (beta: built from their docs, not yet tried with the real tools): the same **Turn On**, next to each one.
   - Codex: changes `~/.codex/hooks.json`. Codex skips new hooks until you approve them: type `/hooks` in Codex, or open Settings → Hooks in its app. It asks again when they change.
   - Gemini CLI: changes `~/.gemini/settings.json`.
   - Copilot CLI: adds a file of Isola's own, `~/.copilot/hooks/isola.json`, and Turn Off deletes it.
3. **Terminal (zsh)**: click **Copy** and add the snippet to `~/.zshrc`.
4. **GitHub repositories**: add `owner/repo` names and run `gh auth login` once.

After an update, copy the terminal snippet again and replace the old one: an older copy keeps working, but shows more than it needs to. For the assistants, click **Update** if Settings shows it.

The hook script (`isola-hook`, bundled in `Isola.app/Contents/Resources`) talks to the app through `isola://` URLs.

### Privacy

- AI and translation run entirely on this Mac.
- File sharing stays on the local network, encrypted with TLS using your pre-shared key; nothing goes through a server.
- Developer activities read local hook events; the only network use is `gh` talking to GitHub.
- No accounts, analytics or tracking. Isola only goes online to check for updates and for the widgets you turn on:
  - Updates: once a day GitHub is asked for the latest release number. Turn it off in Settings → About. Clicking Install downloads the release from GitHub with [Sparkle](https://sparkle-project.org); it sends no information about your Mac.
  - Weather: [Open-Meteo](https://open-meteo.com) gets the city you picked, or your location rounded to about 1 km.
  - Stocks: Yahoo Finance gets the symbols on your watchlist.
  - Sports: ESPN gets the leagues you follow.

## Roadmap

0. Skeleton (done): notch window, island states, settings, status item
1. Core island (done): Now Playing with artwork, output switcher and visualizer; system HUDs for volume, brightness, keyboard backlight, Caps Lock, battery, Bluetooth, Focus and the mic/camera indicator; file shelf; themes; fullscreen rules; widget layout
2. Productivity (done): calendar, reminders, clipboard, keep-awake, camera mirror, notifications
3. Menu bar (done): system stats, weather, sports and stocks
4. Unique opt-in features (done): focus coach, translate, haptics, notch-to-notch sharing, on-device AI, developer activities
5. Distribution and iPhone research (done): see [docs/Phase5-research.md](docs/Phase5-research.md). Isola ships free, with public source and donations. iPhone call alerts may come later via the system's call banner; iPhone battery isn't reachable.

## Credits

Now Playing on macOS 15.4+ uses the perl technique pioneered by [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD-3-Clause).

Updates are installed by [Sparkle](https://sparkle-project.org) (MIT; its licence ships in the app as `Sparkle-LICENSE.txt`).

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for the guidelines and the terms your contribution is under.

## License

[PolyForm Noncommercial 1.0.0](LICENSE), plus one extra permission: anyone may run Isola for any purpose, including at work.

In short:

- **You may** use Isola, change it, and share it (changed or not) for free.
- **You may not** sell Isola, charge for it, bundle it into something you sell, or use it in any other commercial way beyond running it.
- **Forks** need their own name and icon. See [TRADEMARKS.md](TRADEMARKS.md).
- **No warranty.** Isola comes as is. Mac Care's cleanup and uninstaller only move items to the Trash, and only after you confirm the list, but check what you approve.
- **Donations** are a thank-you. They don't buy support, features or the right to sell Isola. If Isola is useful to you, you can [buy me a coffee](https://buymeacoffee.com/petanik).

Want to use Isola commercially? Ask the author for a separate licence.

Isola is not affiliated with, endorsed by or sponsored by Apple Inc. Apple, Mac, MacBook, macOS and Dynamic Island are trademarks of Apple Inc.
