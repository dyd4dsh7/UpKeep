import SwiftUI

struct UpdateDecisionHeader: View {
    @UpkeepStoreReference private var store
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 25

    let review: () -> Void

    var body: some View {
        let batch = store.availableBatchUpdateItems
        let systemCount = store.macOSUpdates.count { !$0.isFullInstaller }
        let summary = detail(batchCount: batch.count, recommendedCount: batch.count { store.reviewGroup(for: $0) == .automatic },
                             systemCount: systemCount)
        let action = primaryAction(batchCount: batch.count, systemCount: systemCount)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .fixedSize()

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                briefing(summary)
                Spacer(minLength: 0)
                action
            }
            VStack(alignment: .leading, spacing: 14) {
                briefing(summary)
                action
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background {
            LinearGradient(colors: scheme == .dark
                ? [UpkeepPalette.navy, Color(red: 0.06, green: 0.19, blue: 0.39)]
                : [Color(red: 0.91, green: 0.95, blue: 1), Color(red: 0.83, green: 0.90, blue: 1)],
                startPoint: .leading, endPoint: .trailing)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(UpkeepPalette.accent(in: scheme).opacity(0.18))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private func briefing(_ summary: String) -> some View {
        HStack(spacing: 13) {
            WorkspaceGlyph(systemImage: symbol, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .tracking(-0.8)
                    .foregroundStyle(scheme == .dark ? Color.white : UpkeepPalette.navy)
                    // A scan replaces an entire sentence, not just a number.
                    // Crossfade it without rasterizing each intermediate glyph.
                    .contentTransition(.opacity)
                    .upkeepAnimated(for: store.totalUpdateCount, animation: UpkeepMotion.quick)
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(scheme == .dark ? UpkeepPalette.sky : UpkeepPalette.navy.opacity(0.78))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func primaryAction(batchCount: Int, systemCount: Int) -> some View {
        if batchCount > 0 {
            Button(action: review) {
                Text("Review Updates…")
            }
            .disabled(store.isWorking(.unifiedBatch))
        } else if systemCount > 0, store.settings.checkMacOS {
            Button {
                store.selection = .macOSUpdates
            } label: {
                Label("Review macOS Updates", systemImage: "arrow.right")
            }
        } else if store.updateCheckState == .disabled {
            SettingsLink {
                Label("Open Settings", systemImage: "gearshape")
            }
        } else {
            Button {
                Task { await store.scan() }
            } label: {
                Label(store.isScanning ? "Checking…" : "Check for Updates", systemImage: "arrow.clockwise")
            }
            .disabled(store.isScanning)
        }
    }

    private var title: String {
        let total = store.totalUpdateCount
        if total > 0 { return "\(WorkspaceSummary.count(total, "update", "updates")) available" }
        return store.updateCheckState == .complete
            ? "You’re up to date"
            : store.updateCheckState.title(lastChecked: store.lastChecked)
    }

    private func detail(batchCount: Int, recommendedCount: Int, systemCount: Int) -> String {
        if batchCount > 0 {
            let attention = batchCount - recommendedCount
            var parts: [String] = []
            if recommendedCount > 0 { parts.append("\(recommendedCount.formatted()) recommended") }
            if attention > 0 { parts.append("\(attention.formatted()) to review") }
            if systemCount > 0 { parts.append("\(systemCount.formatted()) via Software Update") }
            let manual = store.totalUpdateCount - batchCount - systemCount
            if manual > 0 { parts.append("\(manual.formatted()) manual") }
            return parts.joined(separator: " · ")
        }
        if systemCount > 0 {
            return "Install macOS updates through Software Update."
        }
        if store.totalUpdateCount > 0 {
            return "Choose an update below to see its installation options."
        }
        return store.updateCheckState.detail(lastChecked: store.lastChecked)
    }

    private var symbol: String {
        store.totalUpdateCount > 0 ? "arrow.down.circle.fill" : store.updateCheckState.symbol
    }
}
