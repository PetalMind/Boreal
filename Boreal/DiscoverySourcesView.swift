import SwiftUI

/// Where the information in Discovery comes from and what it does not promise.
struct DiscoverySourcesView: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: BorealSpacing.group) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Data sources").font(.title2.weight(.semibold))
                Text("Compatibility reports: AppleGamingWiki. Store metadata and artwork: Steam. Price data: IsThereAnyDeal when configured.")
                    .foregroundStyle(.secondary)
            }
            if let notice = store.discoveryCatalog?.sourceNotice {
                Label { Text(LocalizedStringKey(notice)) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.callout)
            }
            VStack(alignment: .leading, spacing: 14) {
                row("Compatibility ratings", "Community reports for Native, Rosetta 2, CrossOver, Wine and Parallels.", "checkmark.seal")
                row("Performance insights", "Read hardware and configuration reports on the source page.", "chart.bar")
                row(
                    "Save for later",
                    "Save games you’re interested in Discovery. Adding to your library is a separate action.",
                    "bookmark"
                )
            }
            Text(
                "A macOS listing does not confirm Apple Silicon or current macOS compatibility. ‘Runs well’ requires an excellent or good community rating; reaching a menu is insufficient."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            HStack {
                Link("Open compatibility documentation ↗", destination: AppleGamingWikiDiscoveryService.masterListURL)
                Spacer(minLength: 12)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(28)
        .frame(width: 480)
    }

    private func row(_ title: LocalizedStringKey, _ description: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(description).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
