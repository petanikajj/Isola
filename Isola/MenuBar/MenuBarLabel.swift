import AppKit

/// What one menu bar item shows: a small template symbol and 11 pt monospaced-digit text.
struct MenuBarLabel: Equatable {
    var symbol: String?
    var text: String
    var tint: NSColor? = nil
}
