import AppKit
import SwiftUI

struct CleanerExclusionsView: View {
    @Binding var exclusions: CleanerExclusions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Cleaner Exclusions", detail: "Stored on this Mac. Exclusions only affect Cleaner.",
                             systemImage: "eye.slash")
            if exclusions.rules.isEmpty {
                WorkspaceEmptyState("No exclusions", systemImage: "eye",
                                    description: Text("Use the menu beside a result to keep an app, project or location out of future scans."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(exclusions.rules) { rule in
                            HStack(spacing: 12) {
                                Image(systemName: rule.kind == .app ? "app" : "folder")
                                    .frame(width: 22).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.kind.rawValue).fontWeight(.medium)
                                    Text(verbatim: rule.label).font(.callout).foregroundStyle(.secondary)
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Button("Include Again") { exclusions.rules.removeAll { $0 == rule } }
                                    .accessibilityLabel("Include \(rule.label) in the next scan")
                            }
                            Divider()
                        }
                        Text("Scan again to refresh results after including a location. Nothing is selected automatically.")
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(UpkeepLayout.pageInset)
                }
            }
            WorkspaceDialogFooter {
                Button("Exclude Folder…", systemImage: "folder.badge.minus") {
                    guard let window = NSApp.keyWindow else { return }
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.resolvesAliases = false
                    panel.prompt = "Exclude"
                    panel.beginSheetModal(for: window) { response in
                        guard response == .OK, let url = panel.url, url.isFileURL, url.path != "/" else { return }
                        let rule = CleanerExclusions.Rule(kind: .path, value: url.standardizedFileURL.path)
                        if !exclusions.rules.contains(rule) { exclusions.rules.append(rule) }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 552, height: 412)
        .upkeepWorkspaceAppearance()
    }
}

struct ExcludeResultMenu: View {
    let item: AppDataLocator.Item
    let exclude: (CleanerExclusions.Rule) -> Void

    var body: some View {
        Menu {
            ForEach(item.exclusionRules) { rule in
                Button(title(for: rule)) { exclude(rule) }
            }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 20, height: 20)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Exclude from Cleaner")
            .accessibilityLabel("Exclude \(item.owner.name) from Cleaner")
    }

    private func title(for rule: CleanerExclusions.Rule) -> String {
        switch rule.kind {
        case .app: "Exclude \(item.owner.name) from Cleaner"
        case .project: "Exclude This Project"
        case .path: rule.value == item.id ? "Exclude This Location" : "Exclude Enclosing Folder"
        }
    }
}
