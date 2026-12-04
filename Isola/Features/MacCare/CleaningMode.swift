import AppKit
import Carbon.HIToolbox
import CoreGraphics
import SwiftUI

/// Counts Esc presses; `needed` presses, each within `gap` seconds of the previous one, complete the sequence.
struct EscCounter {
    static let needed = 5
    static let gap: TimeInterval = 1.5
    private(set) var count = 0
    private var last: TimeInterval?

    /// `time` is monotonic seconds (systemUptime). Returns true on the press that completes the sequence.
    mutating func press(at time: TimeInterval) -> Bool {
        count = last.map { time - $0 <= Self.gap } == true ? count + 1 : 1
        last = time
        guard count >= Self.needed else { return false }
        reset()
        return true
    }

    /// Any other key starts the count over, so wiping across Esc among other keys doesn't exit.
    mutating func reset() {
        count = 0
        last = nil
    }
}

/// Black windows over every screen and a session event tap that swallows the keyboard, so it can be wiped.
/// The mouse keeps working: Done on the screen with the pointer exits, as do 5 quick presses of Esc.
@Observable final class CleaningMode {
    private(set) var isActive = false
    /// Why the keyboard isn't locked (the tap gets no keys, so only the screen is covered); nil while it is.
    private(set) var lockProblem: String?
    /// Esc presses so far toward the exit, for the dots under the hint (0 once the count lapses or restarts).
    private(set) var escPresses = 0
    @ObservationIgnored private var lapse: Task<Void, Never>?

    @ObservationIgnored private var windows: [NSWindow] = []
    @ObservationIgnored private var port: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var escCounter = EscCounter()
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// The app to give the keyboard back to afterwards.
    @ObservationIgnored private var previousApp: NSRunningApplication?

    private static let escKeyCode: Int64 = 53
    private static let sysDefined = CGEventType(rawValue: 14)!   // NX_SYSDEFINED: media, brightness, power keys
    private static let mediaKeySubtype: Int16 = 8       // NX_SUBTYPE_AUX_CONTROL_BUTTONS
    private static let mouseButtonsSubtype: Int16 = 7   // NX_SUBTYPE_AUX_MOUSE_BUTTONS

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.showWindows()
            }
        }
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        escCounter = EscCounter()
        escPresses = 0
        // Not the frontmost app: that is already Isola when the mode starts from its menu bar panel.
        previousApp = NSWorkspace.shared.menuBarOwningApplication
        installTap()
        checkLock()
        watch = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.checkLock()
            }
        }
        // Also with the tap: keys that skip it (no Accessibility, or Secure Event Input on) reach our key
        // window and must not trigger its controls. Keys the tap swallows never get here.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .systemDefined]) { [weak self] event in
            guard event.type == .keyDown else {
                if event.type == .flagsChanged || event.subtype.rawValue == Self.mediaKeySubtype { self?.restartCount() }
                return event
            }
            self?.key(isEsc: event.keyCode == UInt16(Self.escKeyCode), isRepeat: event.isARepeat)
            return nil   // no beeps, nothing else handles keys here
        }
        showWindows()
        NSApp.activate()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        watch?.cancel()
        removeTap()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        lapse?.cancel()
        // The keyboard is already back; the black fades out instead of vanishing.
        let closing = windows
        windows = []
        closing.forEach { $0.ignoresMouseEvents = true }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            closing.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated {   // AppKit calls it on the main thread
                closing.forEach { $0.orderOut(nil) }
                self.returnFocus()
            }
        }
    }

    /// Without this Isola stays active with no window, and typing goes nowhere until a click.
    private func returnFocus() {
        guard !isActive, let previousApp, !previousApp.isTerminated, NSApp.isActive,
              !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
        self.previousApp = nil
    }

    /// Every second while active: the tap can be switched off, Accessibility revoked or Secure Event Input turned on midway.
    private func checkLock() {
        guard isActive else { return }
        let trusted = Permissions.accessibility
        if !trusted { removeTap() } else if port == nil { installTap() }
        if let port, !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        let problem = Self.lockProblem(accessibility: trusted, tapEnabled: port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false,
                                       secureInput: IsSecureEventInputEnabled())
        if lockProblem != problem { lockProblem = problem }
    }

    static func lockProblem(accessibility: Bool, tapEnabled: Bool, secureInput: Bool) -> String? {
        if !accessibility { return "Keyboard isn't locked — allow Accessibility in Isola Settings → Permissions" }
        if !tapEnabled { return "Keyboard isn't locked — macOS didn't let Isola block it" }
        if secureInput { return "Keyboard isn't locked — another app is using secure keyboard entry" }
        return nil
    }

    private func key(isEsc: Bool, isRepeat: Bool) {
        guard isEsc else { restartCount(); return }
        guard !isRepeat else { return }
        // Deferred: this can run inside the tap's own callback, which must not tear the tap down.
        if escCounter.press(at: ProcessInfo.processInfo.systemUptime) {
            escPresses = EscCounter.needed   // all dots full as it exits
            Task { self.stop() }
            return
        }
        showEscPresses()
        // The next press would start over after the gap, so the dots empty then too.
        lapse?.cancel()
        lapse = Task { [weak self] in
            try? await Task.sleep(for: .seconds(EscCounter.gap))
            guard !Task.isCancelled else { return }
            self?.escPresses = 0
        }
    }

    private func restartCount() {
        escCounter.reset()
        showEscPresses()
    }

    private func showEscPresses() {
        if escPresses != escCounter.count { escPresses = escCounter.count }
    }

    private func installTap() {
        // Checked first so a missing permission never triggers a system prompt mid-cleaning.
        guard Permissions.accessibility else { return }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, Self.sysDefined]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: cleaningTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
    }

    private func removeTap() {
        if let port, let source {
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(port)
        }
        port = nil
        source = nil
    }

    /// Returns true to swallow the event.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port, Permissions.accessibility { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        case .keyDown:
            key(isEsc: event.getIntegerValueField(.keyboardEventKeycode) == Self.escKeyCode,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            return true
        case .keyUp:
            return true   // Esc's own key-up must not restart the count
        case Self.sysDefined:
            // Also carries things that aren't keys, such as mouse buttons: only the keys restart the count.
            let subtype = NSEvent(cgEvent: event)?.subtype.rawValue
            if subtype == Self.mediaKeySubtype { restartCount() }
            return subtype != Self.mouseButtonsSubtype
        default:
            // Media/brightness keys and modifiers sit next to Esc: a wipe across them restarts the count.
            restartCount()
            return true
        }
    }

    /// One window per screen (rebuilt when screens change); the controls go on the screen with the pointer.
    private func showWindows() {
        let fadeIn = windows.isEmpty   // a rebuild for a screen change stays covered throughout
        windows.forEach { $0.orderOut(nil) }
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let active = screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? screens.first
        windows = screens.map { screen in
            let window = CoverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.alphaValue = fadeIn ? 0 : 1
            if screen == active {
                window.contentView = NSHostingView(rootView: CleaningScreen(mode: self, animateIn: fadeIn))
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
            return window
        }
        guard fadeIn else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            windows.forEach { $0.animator().alphaValue = 1 }
        }
    }
}

/// Borderless windows can't become key by default; ours must, for the Done button and the Esc fallback.
private final class CoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    /// Done must work even if one of Isola's alerts is open underneath.
    override var worksWhenModal: Bool { true }
}

private struct CleaningScreen: View {
    let mode: CleaningMode
    /// False for a rebuild after a screen change: the controls are already up, so they don't fade in again.
    let animateIn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "keyboard")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.white.opacity(0.5))
            Text(mode.lockProblem == nil ? "Keyboard locked for cleaning · Press Esc 5 times to exit" : "Press Esc 5 times to exit")
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
            EscDots(count: mode.escPresses)
            if let problem = mode.lockProblem {
                Text(problem)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.orange)
            }
            Button { mode.stop() } label: {
                Text("Done")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 120, height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .padding(40)
        // In once the black is up: a soft scale and fade (a fade alone under Reduce Motion).
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown || reduceMotion ? 1 : 0.94)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .onAppear {
            guard animateIn else { shown = true; return }
            withAnimation((reduceMotion ? Motion.fade : Motion.settle).delay(0.3)) { shown = true }
        }
    }
}

/// One dot per Esc press needed; they fill as Esc is pressed and empty when the count starts over.
private struct EscDots: View {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<EscCounter.needed, id: \.self) { i in
                Circle()
                    .fill(.white.opacity(i < count ? 0.85 : 0.18))
                    .frame(width: 7, height: 7)
                    .scaleEffect(i < count && !reduceMotion ? 1.2 : 1)
            }
        }
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.3, bounce: 0.4), value: count)
        .accessibilityElement()
        .accessibilityLabel("Esc pressed \(count) of \(EscCounter.needed) times")
    }
}

private nonisolated func cleaningTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                             _ info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let mode = Unmanaged<CleaningMode>.fromOpaque(info).takeUnretainedValue()
    // The run-loop source lives on the main run loop, so this is the main thread.
    nonisolated(unsafe) let unsafeEvent = event
    let swallow = MainActor.assumeIsolated { mode.handle(type, unsafeEvent) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
