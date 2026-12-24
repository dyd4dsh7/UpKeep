import SwiftUI

/// The sidebar and the compact editor edit the same settings. Opening the
/// editor never starts a separate monitoring session or asks for permissions.
struct MonitorView: View {
    @ObservedObject var settings: AppSettings
    @UpkeepStoreReference private var store

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Monitor", detail: "Menu bar and activity settings",
                             systemImage: SidebarDestination.monitor.headerSystemImage) {
                Toggle("Show in menu bar", isOn: $settings.showMenuBarItem)
                    .toggleStyle(.switch).controlSize(.small)
            }
            ScrollView {
                MenuBarOptions(settings: settings, workspace: true, suspended: store.navigation.workspace == .closed,
                               history: store.macMonitor.healthHistory,
                               inspect: { MenuBarController.shared.toggleDashboard($0) }) { store.selection = .dashboard }
                    .frame(maxWidth: 960)
                    .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

struct MonitorLayoutsView: View {
    @ObservedObject var settings: AppSettings
    @UpkeepState private var replacing: MonitorSlot?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Saved layouts", systemImage: "rectangle.3.group").font(.headline)
            ForEach(MonitorSlot.allCases, id: \.self) { slot in
                let saved = settings.monitorLayouts[slot]
                let current = saved == MonitorLayout(settings)
                HStack(spacing: 11) {
                    Image(systemName: slot.symbol).frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(slot.rawValue).fontWeight(.medium)
                        Text(saved.map { layout in
                            current ? "Current layout" : "\(layout.pins.count) readings · \(layout.gap.rawValue.lowercased()) spacing"
                        } ?? "No layout saved").foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    if let saved {
                        Button("Apply") { settings.useMonitorLayout(saved) }.disabled(current)
                    }
                    Button("Save Current") {
                        if saved == nil { settings.monitorLayouts[slot] = MonitorLayout(settings) }
                        else { replacing = slot }
                    }.disabled(current)
                }
                Divider()
            }
            Text("Save pins, order, labels and appearance. Applying a layout keeps your current sources, privacy and alert settings.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .alert("Replace the saved layout?", isPresented: Binding(
            get: { replacing != nil }, set: { if !$0 { replacing = nil } }
        ), presenting: replacing) { slot in
            Button("Cancel", role: .cancel) {}
            Button("Replace") { settings.monitorLayouts[slot] = MonitorLayout(settings) }
        } message: { slot in
            Text("Your current menu bar will replace the \(slot.rawValue) layout.")
        }
    }
}

struct MonitorFormatEditor: View {
    @ObservedObject var settings: AppSettings
    let metric: MenuBarMetric
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let format = $settings.monitorPreferences.design[metric]
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(metric.title, systemImage: metric.symbol).font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Label")
                    TextField(metric.shortName, text: Binding(
                        get: { format.wrappedValue.title },
                        set: { format.wrappedValue.title = MenuAppearance.Format.shortTitle($0) }
                    )).accessibilityLabel("Custom label").textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Text size")
                    Picker("Text size", selection: format.size) {
                        ForEach(MenuAppearance.FontSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("Space after")
                    Picker("Space after", selection: format.gap) {
                        Text("Match layout").tag(Optional<MonitorPreferences.Spacing>.none)
                        ForEach(MonitorPreferences.Spacing.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Style")
                    MonitorStylePicker(settings: settings, metric: metric)
                }
            }
            Text("Leave the label empty to use the original. Stacked readings share the larger spacing.")
                .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            Button("Reset Formatting") {
                var next = settings.monitorPreferences
                next.design[metric] = .init()
                next.styles[metric] = nil
                settings.monitorPreferences = next
            }.buttonStyle(.link)
        }
        .controlSize(.small).padding(15).frame(width: 322).upkeepWorkspaceAppearance()
    }
}
