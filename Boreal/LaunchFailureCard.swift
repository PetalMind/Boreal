import SwiftUI

/// Explains why the last launch failed and offers the one repair that fits.
struct LaunchFailureCard: View {
    @Environment(BorealStore.self) private var store
    let application: WindowsApplication
    let showDetails: () -> Void
    @State private var repair: LaunchRepair?
    @State private var confirmsRebuild = false
    @State private var errorMessage: String?

    private var diagnosis: LaunchFailureDiagnosis? { store.lastLaunchDiagnoses[application.id] }
    private var isRepairing: Bool { store.launchRepairs.contains(application.id) }

    var body: some View {
        Group {
            if application.status == .needsAttention || isRepairing, let diagnosis { card(diagnosis) }
        }
        .task(id: "\(application.status.rawValue)-\(diagnosis?.category.rawValue ?? "")") {
            guard application.status == .needsAttention else { return }
            // Diagnoses are not saved; the log of the last session still is.
            if diagnosis == nil { await store.diagnoseLaunchFailure(for: application.id) }
            repair = await store.suggestedLaunchRepair(for: application.id)
        }
        .confirmationDialog("Rebuild the game's environment?", isPresented: $confirmsRebuild) {
            Button("Rebuild and play") { perform(.rebuildEnvironment) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Boreal backs up your saves, creates a new Windows environment and removes the old one. Other changes made inside the old environment are lost.")
        }
    }

    private func card(_ diagnosis: LaunchFailureDiagnosis) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(diagnosis.category.playerTitle).font(.body.weight(.semibold))
                    Text(repair?.explanation ?? diagnosis.category.playerAdvice)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if repair == .enableAVX, application.usesSharedSteamGameSession {
                        Text("Quit Steam in its Windows environment first. The setting applies when Steam starts again.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    if isRepairing {
                        ProgressView().controlSize(.small)
                        Text("Repairing…").foregroundStyle(.secondary)
                    } else {
                        if let repair {
                            Button(repair.buttonTitle) {
                                if repair == .rebuildEnvironment { confirmsRebuild = true } else { perform(repair) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("Show details", action: showDetails).buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
        .accessibilityElement(children: .contain)
    }

    private func perform(_ repair: LaunchRepair) {
        errorMessage = nil
        // The store keeps working when the player leaves the page.
        Task {
            do {
                try await store.performLaunchRepair(repair, for: application.id)
            } catch {
                errorMessage = SecretRedactor.redact(error.localizedDescription)
            }
        }
    }
}
