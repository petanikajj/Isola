# Phase 5 spike: iPhone Link and distribution

Notes from 2026-11-28 on whether Isola can offer iPhone integration and how to distribute it. Probes were read-only.

**Outcome:** Isola is free, with public source under PolyForm Noncommercial 1.0.0 (see [LICENSE](../LICENSE)), supported by donations. iPhone Link was not built; iPhone call alerts remain a possible future addition.

## iPhone Link

| Data | Route | Verdict |
|---|---|---|
| Calls | CallKit `CXCallObserver` | **No.** `API_UNAVAILABLE(macos)` in the macOS 27.2 SDK. |
| Calls | Read the incoming-call banner macOS shows for "Calls on Other Devices", via Accessibility (extends `NotificationMirror`) | **Viable, untested.** Needs one real call to capture the banner's AX layout. Answer/decline = AXPress on the system buttons. |
| Calls | Private `TelephonyUtilities` (`TUCallCenter`) | Maybe. Loads unsigned; returned nothing with no call active; `callservicesd` may gate non-Apple clients. |
| Notifications | iPhone Mirroring delivers iPhone alerts to the Mac (macOS 15+, iOS 18+, not in the EU) | **Likely free already:** they should reach Isola's existing Notification mirror. Not seen end to end. |
| Notifications | BLE ANCS with the Mac as consumer | **No.** ANCS consumer APIs are iOS-only. |
| Battery | Private `BatteryCenter` (`BCBatteryDeviceController +_sharedPowerSourceController`) | **No.** Empty list from an ad-hoc binary *and* from Apple-signed `/usr/bin/perl`, even with AirPods connected. Gated in the daemon. |
| Battery | AirBattery approach (libimobiledevice over USB-trusted LAN + BLE sniffing) | Works for them, but AGPL-3.0 and 1–2 weeks to reimplement. |
| Anything | Companion iOS app | Not now: iOS kills background links; no access to other apps' notifications. |

Context: macOS 26+ already shows iPhone Live Activities (incl. calls) natively, and macOS 27.3 (Dec 2026) brings them to more Macs. DynamicLake is the only notch app found advertising iPhone call alerts; nobody ships iPhone battery.

**Possible future work:** a small, experimental call alert. Step 1: capture one real Continuity call banner's AX tree. Step 2: turn it into a call activity with answer/decline. Skip battery.

Bundle id check: Notification Center's process is now `NotificationCenter.app`, but its bundle id is still `com.apple.notificationcenterui`, so the mirror's lookup is fine.

## Distribution

- **Mac App Store: no.** The sandbox and the private-API rule (2.5.1) remove the features that make Isola Isola: Now Playing (MediaRemote via perl), media-key HUD replacement, brightness, notification mirroring, selection reading, sensors, `lsof`/`gh`.
- **Notarization works for us, in principle.** It is a malware scan, not App Review. `/usr/bin/perl` has no hardened runtime or library validation (`flags=0x0`), and Isola never loads the dylib itself, so no `disable-library-validation` entitlement. Untested with a real notarized build.
- **Requirements for any direct download:**
  - Developer ID certificate, which needs the paid Apple Developer Program ($99/yr).
  - Hardened runtime (not yet enabled).
  - `notarytool`, then `syspolicy_check distribution`.
  - Sparkle 2 for updates.
- **Market:**
  - Alcove $12.99 and NotchNook $15/$19, both one-time.
  - DynamicLake and MediaMate are paid (prices unconfirmed).
  - boring.notch and Atoll are free and open source under GPL-3.0, and boring.notch ships un-notarized.
- **Risk of charging:** the hero feature (Now Playing) rests on a workaround Apple could close in a point release, as 15.4 did once.

| Option | Pros | Cons |
|---|---|---|
| Free + open source (GPL-3.0 or MIT), notarized | Least effort; no refund/support pressure if Apple breaks something | No revenue; competes with boring.notch/Atoll on features |
| Paid direct (~$12–15 one-time, Paddle/Lemon Squeezy + license keys + Sparkle) | Revenue; Isola has more features than paid rivals | 1–3 weeks of pipeline work; customers exposed to macOS breakage |
| Open core (free base, paid Pro: AI, dev activities, sharing, menu bar) | Adoption plus revenue | Most work: feature gating, repo split |
| Setapp | Usage revenue, no payments work | Needs acceptance; bans Sparkle/license keys (second build flavor) |

**First decision (2026-11-28, replaced below):** free and open source under GPL-3.0, with donations. A paid tier could be reconsidered if adoption warrants it.

**Changed 2026-12-02:** licence switched to PolyForm Noncommercial 1.0.0 (plus permission to run it at work), because GPL-3.0 lets anyone sell copies. Isola stays free with public source; only the author can sell or license it commercially.

## Open tests

1. A real iPhone call while Isola logs the banner's AX tree.
2. A notarized, hardened build: does perl still load `libIsolaMediaRemote.dylib`? (`notarytool`, `stapler validate`, `syspolicy_check distribution`)
3. One iPhone notification via iPhone Mirroring: does the existing mirror show it?
