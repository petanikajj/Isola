# Island without a notch, and clipboard history off by default

Short design, approved by Peter 2026-12-16.

## Why
With the lid closed at a desk, or on a Mac without a notch, Isola shows nothing and says nothing. Alcove and
boring.notch draw a pretend notch instead. Separately, clipboard history starts on without telling anyone.

## Goals
- No notched screen → the island appears on the main screen (the one with the menu bar), centred on a pretend
  notch the height of the menu bar and the usual notch width.
- A notched screen still wins whenever there is one: with the lid open nothing changes.
- New installs start with Clipboard History off. Existing users keep their saved setting.

## Non-goals
- No island per screen, no following the mouse between screens, no new setting.
- No "no notch" message: there is always a main screen now, so it isn't needed.

## Approaches considered
1. **Notch first, else main screen (picked).** One place changes (`NotchGeometry.current()`); everything else is
   already sized from the notch rect.
2. Follow the mouse to the active screen. Alerts could land on a screen you aren't looking at; more code.
3. One island per screen. The window controller and model assume one island; alerts would double.

## Design
- `NotchGeometry.current()`: if a screen has `safeAreaInsets.top > 0`, as today. Otherwise
  `NSScreen.screens.first`, with a notch rect 185 pt wide (`IslandModel`'s default) and as tall as its menu bar
  (`frame.maxY - visibleFrame.maxY`), falling back to 24 pt when the menu bar is set to hide itself.
- Screen changes already call `reposition()`, so closing or opening the lid moves the island.
- `Feature.enabledByDefault` drops `.clipboard`. Stored feature sets are untouched, so only new installs change.
- README Requirements: a notch is no longer needed.

## Left to the builder
- The pretend-notch maths goes in a pure function with one unit test.
