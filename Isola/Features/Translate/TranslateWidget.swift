import SwiftUI
@preconcurrency import Translation

struct TranslateWidget: View {
    @Environment(TranslateService.self) private var service
    @Environment(\.panelOpenedFor) private var openedFor
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var service = service
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "character.book.closed").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                TextField("Translate or define…", text: $service.query)
                    .textFieldStyle(.plain).font(.system(size: 10.5))
                    .focused($focused)
                    .onSubmit { service.lookUp(service.query) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))

            if service.pending.isEmpty {
                Text("Select text, then press ⌃⌥D")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if service.isTranslating {
                            ProgressView().controlSize(.small).scaleEffect(0.7).frame(height: 14)
                        }
                        if let translation = service.translation {
                            if let source = service.sourceLanguage {
                                Text("\(source) → \(service.targetLabel)")
                                    .font(.system(size: 8.5)).foregroundStyle(.white.opacity(0.6))
                            }
                            Text(translation).font(.system(size: 12)).textSelection(.enabled)
                        }
                        if let definition = service.definition {
                            Text(definition).font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                                .textSelection(.enabled)
                        }
                        if service.definition == nil && service.translation == nil && !service.isTranslating {
                            Text(service.translationFailed ? "Translation unavailable for this language"
                                                           : "Already in \(service.targetName)")
                                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .islandCard(width: IslandLayout.largeCard)
        .onAppear { if openedFor == .translate { focused = true } }   // the AI field sits above it
        // Also runs on every mount: only translate when a lookup is waiting for one. A collapse cancels the
        // task; leaving isTranslating set makes the next mount pick the same text up again.
        .translationTask(service.translationConfiguration) { session in
            let text = service.pending
            guard service.isTranslating else { return }
            do {
                let result = try await session.translate(text)
                service.receive(translation: result.targetText, for: text, source: result.sourceLanguage)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { service.receive(translation: nil, for: text) }
            }
        }
    }
}
