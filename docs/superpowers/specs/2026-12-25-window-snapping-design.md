# Window snapping

Short design, approved 2026-12-25 (with "offer windows too").

## Why
Arrange windows quickly, as Windows 11's snap layouts do: no shortcuts, no second app. The notch is the natural target.

## Goals
- Drag a window into the notch: the island opens with five layouts (halves, two thirds + third, thirds, quarters, full).
  Let go on a spot and the window fills that part of the screen, leaving the menu bar and Dock visible.
- After a snap that leaves room, the island stays open with the other open windows. A click puts one in the next empty
  spot, until the spots or the windows run out.
- "Window Snapping" switch in Settings → Island, off by default. Needs Accessibility.

## Non-goals
- Keyboard shortcuts, custom layouts, screen-edge snapping, remembering groups, window thumbnails (Screen Recording).
- Snapping to another screen than the island's.

## Approaches considered
1. **Extend the island's drag handling (picked).** The mouse monitors, open/close and geometry are there already.
2. A separate overlay window. Its own geometry, fullscreen and style handling, all of it a copy.
3. macOS's own tiling. No public way to place another app's window.

Where to offer the other windows: **in the island (picked)**, since the pointer is already there after the drop. In the
empty spot, as Windows does, means a second overlay and a trip across the screen.

## Design
- **Is it a window drag?** The front window under the mouse-down point is sampled until its origin changes while its
  size stays the same as in the last sample. File, text and tab drags don't move a window; resizing changes the size.
- **Trigger:** the pointer enters the notch strip. Not the Shelf's 40 pt margin: title bars at the top of the
  screen lie in it. The strip itself is never a spot, so opening can't snap by accident.
- **Picking:** the controller finds the spot under the pointer, since another app owns the drag and SwiftUI gets no
  hover. Each layout's column is a target over the full card height. Leaving the island closes it.
- **Moving:** the window is matched by window id. Size, position, size, then read back; a window that won't shrink is
  shifted to stay on screen, one that can't resize is only moved.
- **A missed mouse-up** cancels.
- **Mission Control:** a hard push into the top edge opens it (macOS, on by default). Isola's settings show whether it
  is on and open the page with the switch; Isola doesn't change it itself.

## Checks
- Tests: layouts cover the screen, hit testing per style, coordinates with a second screen, move vs resize, phases.
- By hand: real drags, a fast slam into the top (Mission Control), sideways under the notch, a stubborn window, Chrome.
