import SwiftUI

struct StocksPopover: View {
    @Environment(StocksService.self) private var service

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stocks & Crypto").font(.system(size: 12, weight: .semibold))
            if service.watchlist.isEmpty {
                Text("Add symbols in Settings → Menu Bar → Weather, Sports & Stocks")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ForEach(service.watchlist, id: \.self) { row($0) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("Data from Yahoo Finance · may be delayed")
                if service.isStale { Text("Couldn't update, showing last prices") }
            }
            .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }

    private func row(_ symbol: String) -> some View {
        let quote = service.quote(for: symbol)
        let tint: Color = quote.map { $0.isUp ? .green : .red } ?? .secondary
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(symbol).font(.system(size: 12, weight: .bold)).lineLimit(1)
                Text(quote?.name ?? (service.notFound.contains(symbol) ? "No price found" : "No data yet"))
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let quote {
                Sparkline(values: quote.sparkline, color: tint)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(quote.priceText)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Text(quote.percentText)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(tint, in: Capsule())
                }
            } else {
                Text("—").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        Path { path in
            guard let lo = values.min(), let hi = values.max(), values.count > 1 else { return }
            let span = hi > lo ? hi - lo : 1
            for (i, value) in values.enumerated() {
                let point = CGPoint(x: 50 * CGFloat(i) / CGFloat(values.count - 1),
                                    y: 18 - 18 * CGFloat((value - lo) / span))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        .frame(width: 50, height: 18)
    }
}
