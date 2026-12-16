# Island without a notch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show the island on the main screen when no screen has a notch, and start new installs with Clipboard History off.

**Architecture:** `NotchGeometry.current()` falls back to a pretend notch on `NSScreen.screens.first`; everything else already sizes itself from `notchRect`. The clipboard change is one entry in `Feature.enabledByDefault`.

**Tech Stack:** Swift 6, AppKit, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-16-island-without-notch-design.md`

## Global Constraints

- A notched screen always wins; with one present nothing changes.
- Pretend notch: 185 pt wide, as tall as the menu bar (`frame.maxY - visibleFrame.maxY`), 24 pt when that is 0.
- Existing users' saved feature sets are untouched.
- Build: `xcodegen generate && xcodebuild -scheme Isola -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Isola -packageAuthorizationProvider netrc build`
- Test: `xcodebuild -scheme Isola -derivedDataPath ~/Library/Developer/Xcode/DerivedData/IsolaTests.noindex -packageAuthorizationProvider netrc test` (never a folder inside the repo: it syncs to iCloud and Spotlight lists the app)

## Review Focus

- Menu bar set to hide itself → height 0 → must use 24 pt (test in Task 1).
- Lid closed / opened while running → island moves screens (existing `didChangeScreenParameters` → `reposition()`; checked by hand in Task 1).
- Fullscreen app on the external monitor → island hides there as on the notch (existing per-screen check; checked by hand).
- Small external screen → the compact black shape sits in the empty middle of the menu bar (checked by hand).
- Existing user who had clipboard on → still on (test in Task 2).

---

### Task 1: Pretend notch

**Files:**
- Modify: `Isola/Window/NotchGeometry.swift`
- Test: `IsolaTests/IslandModelTests.swift` (new `NotchGeometryTests` struct at the end)
- Modify: `README.md` (Requirements: drop "A notched MacBook"; say any Mac, notch optional)

**Interfaces:**
- Produces: `static func pretend(screenFrame: CGRect, visibleFrame: CGRect) -> NotchGeometry`

- [ ] **Step 1: Write the failing tests**

```swift
struct NotchGeometryTests {
    @Test func pretendNotchSitsCentredUnderTheMenuBar() {
        let g = NotchGeometry.pretend(screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                      visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415))
        #expect(g.notchRect == CGRect(x: 1187.5, y: 1415, width: 185, height: 25))
    }

    @Test func hiddenMenuBarFallsBackTo24() {
        let frame = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let g = NotchGeometry.pretend(screenFrame: frame, visibleFrame: frame)
        #expect(g.notchRect.height == 24)
        #expect(g.notchRect.midX == -960)
    }
}
```

- [ ] **Step 2: Run tests, expect a compile failure** (`pretend` undefined).
- [ ] **Step 3: Implement `pretend`, and in `current()` fall back to `screens.first` with `pretend(screenFrame: s.frame, visibleFrame: s.visibleFrame)` when no screen has `safeAreaInsets.top > 0`.** Update the doc comment (nil only when there are no screens).
- [ ] **Step 4: Run tests, expect PASS.**
- [ ] **Step 5: README Requirements line.**
- [ ] **Step 6: Commit** `git commit -m "Island: show on the main screen when there's no notch" -- <files>`

### Task 2: Clipboard History off for new installs

**Files:**
- Modify: `Isola/Settings/Feature.swift` (`enabledByDefault`: remove `.clipboard`)
- Test: `IsolaTests/PreferencesTests.swift`

- [ ] **Step 1: Write the failing tests** in `PreferencesTests`:

```swift
@Test func clipboardStartsOffForNewInstalls() {
    #expect(!Preferences(defaults: makeDefaults()).enabledFeatures.contains(.clipboard))
}

@Test func clipboardStaysOnForExistingUsers() {
    let d = makeDefaults()
    d.set(["media", "clipboard"], forKey: "isola.enabledFeatures")
    d.set(Feature.allCases.map(\.rawValue), forKey: "isola.seenFeatures")
    #expect(Preferences(defaults: d).enabledFeatures.contains(.clipboard))
}
```

- [ ] **Step 2: Run, expect the first to FAIL.**
- [ ] **Step 3: Remove `.clipboard` from `enabledByDefault`.**
- [ ] **Step 4: Run the whole suite, expect PASS** (fix any test that assumed clipboard on by default).
- [ ] **Step 5: Commit** `git commit -m "Clipboard History starts off for new installs" -- <files>`

### Task 3: Check on screen

- [ ] Build Debug, quit the running Isola, open the build; with the lid open the island is on the notch as before.
- [ ] If an external display is attached: close the lid, the island appears centred on the monitor's menu bar; hover opens it.
- [ ] Without a monitor, run with `--test-popups` to confirm nothing changed on the notch.
