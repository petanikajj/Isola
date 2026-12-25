import AppKit
import SwiftUI

/// The five layouts while a window is dragged over the island. After the drop the picked one slides to the left, and
/// the other windows come in beside it: one click each fills the next empty spot.
struct SnapView: View {
    let phase: SnapPhase
    let onPick: (SnapWindow) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layouts: [SnapLayout] {
        if case let .offering(layout, _, _) = phase { [layout] } else { SnapLayout.allCases }
    }
    private var windows: [SnapWindow] {
        if case let .offering(_, _, windows) = phase { windows } else { [] }
    }

    var body: some View {
        HStack(spacing: SnapPicker.gap) {
            ForEach(layouts, id: \.self) { layout in
                tile(layout)
                    .transition(.opacity.animation(.easeOut(duration: 0.12)))   // gone before the windows come in
            }
            if layouts.count == 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                            SnapWindowButton(window: window) { onPick(window) }
                                .staggered(index, offset: CGSize(width: 14, height: 0))
                                .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.8)))
                        }
                    }
                    .frame(height: SnapPicker.size.height)   // also while empty, or the windows come in cut off
                }
            }
        }
        .frame(width: SnapPicker.size.width, height: SnapPicker.size.height, alignment: .leading)
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: layouts)
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: windows)
    }

    private func tile(_ layout: SnapLayout) -> SnapTile {
        switch phase {
        case let .picking(spot): SnapTile(layout: layout, lit: spot?.layout == layout ? spot?.cell : nil)
        case let .offering(_, filled, _): SnapTile(layout: layout, lit: SnapPhase.nextCell(layout, filled: filled), filled: filled)
        }
    }
}

/// A small screen split into a layout's cells.
private struct SnapTile: View {
    let layout: SnapLayout
    var lit: Int?
    var filled: [Int] = []

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.cells.indices, id: \.self) { i in
                let c = layout.cells[i]
                RoundedRectangle(cornerRadius: 4)
                    .fill(lit == i ? Color.accentColor : .white.opacity(filled.contains(i) ? 0.5 : 0.18))
                    .padding(1)
                    .frame(width: c.width * SnapPicker.tile.width, height: c.height * SnapPicker.tile.height)
                    .offset(x: c.minX * SnapPicker.tile.width, y: c.minY * SnapPicker.tile.height)
            }
        }
        .frame(width: SnapPicker.tile.width, height: SnapPicker.tile.height, alignment: .topLeading)
        .animation(.smooth(duration: 0.2), value: lit)
        .animation(.smooth(duration: 0.2), value: filled)
        .accessibilityHidden(true)
    }
}

private struct SnapWindowButton: View {
    let window: SnapWindow
    let action: () -> Void
    @State private var hovering = false
    @State private var icon: NSImage?

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: icon ?? NSImage()).resizable().frame(width: 36, height: 36)
                Text(window.title).font(.system(size: 10)).foregroundStyle(.white).lineLimit(1)
            }
            .padding(6)
            .frame(width: 76)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(hovering ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .onAppear { icon = NSRunningApplication(processIdentifier: window.pid)?.icon }   // once, not on every redraw
        .help(window.title)
        .accessibilityLabel("Fill the empty spot with \(window.title)")
    }
}
