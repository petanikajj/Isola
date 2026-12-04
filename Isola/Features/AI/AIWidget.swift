import SwiftUI

struct AIWidget: View {
    @Environment(AIService.self) private var service
    @Environment(ClipboardStore.self) private var clipboard

    private var clipboardText: String? { service.clipboardIsOn ? AIService.latestText(clipboard.items) : nil }

    var body: some View {
        @Bindable var service = service
        VStack(alignment: .leading, spacing: 5) {
            if let reason = service.unavailableReason {
                Text(reason).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    TextField("Ask anything…", text: $service.prompt)
                        .textFieldStyle(.plain).font(.system(size: 10.5))
                        .onSubmit { service.ask() }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))

                if let attached = service.attachedText {
                    HStack(spacing: 4) {
                        Text("📎 \(String(attached.prefix(40)).replacingOccurrences(of: "\n", with: " "))")
                            .font(.system(size: 9)).lineLimit(1).foregroundStyle(.white.opacity(0.6))
                        Button { service.attachedText = nil } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }

                ScrollView {
                    if service.isResponding && service.answer.isEmpty {
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(service.answer).font(.system(size: 10.5)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 4) {
                    chip("Summarize clipboard") { if let text = clipboardText { service.summarize(text) } }
                        .disabled(clipboardText == nil)
                    if !service.isEmpty { chip("Clear") { service.reset() } }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .islandCard(width: IslandLayout.largeCard)
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 9, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }
}
