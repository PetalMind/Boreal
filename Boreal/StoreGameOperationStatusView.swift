import SwiftUI

extension StoreGameOperationPhase {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .preparing: .Library.preparing
        case .downloading: .Library.downloading
        case .installing: .Library.installing
        case .verifying: .Library.verifying
        }
    }

    var symbol: String {
        switch self {
        case .preparing: "gearshape.2.fill"
        case .downloading: "arrow.down.circle.fill"
        case .installing: "shippingbox.fill"
        case .verifying: "checkmark.shield.fill"
        }
    }
}

/// Progress, pause or failure of an installation, update or repair.
struct StoreGameOperationStatusView: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let currentGame: StoreLibraryGame
    let operation: StoreGameOperationState
    let chooseInstallation: () -> Void

    var body: some View {
        switch operation {
        case .installing(let progress), .preparingEnvironment(let progress):
            progressCard(progress, pauseReason: nil)
        case .paused(let progress, let reason):
            progressCard(progress, pauseReason: reason)
        case .awaitingProvider(let message):
            GameDetailNotice(title: Text(.Library.waitingForStore), message: Text(verbatim: message), symbol: "clock.fill", tint: .blue) {
                HStack {
                    if game.provider == .steam {
                        Button(.Library.refreshSteamStatus, systemImage: "arrow.clockwise") {
                            store.refreshSteamWindowsGame(currentGame)
                        }
                    }
                    Button(.Library.dismiss) { store.clearStoreGameOperation(for: game) }
                }
            }
        case .failed(let message):
            GameDetailNotice(title: Text(.Library.operationFailedTitle), message: Text(verbatim: message), symbol: "exclamationmark.triangle.fill") {
                HStack {
                    retryButton
                    Button(.Library.dismiss) { store.clearStoreGameOperation(for: game) }
                }
            }
        }
    }

    @ViewBuilder private var retryButton: some View {
        if store.canResumeStoreGameOperation(game) {
            Button(.Library.resumeDownload, systemImage: "arrow.clockwise") { store.resumeStoreGameOperation(game) }
        } else if game.provider != .steam, store.isInstalled(currentGame) {
            Button(.Library.tryPreparationAgain, systemImage: "arrow.clockwise") {
                store.clearStoreGameOperation(for: game)
                store.prepareStoreGame(game)
            }
        } else {
            Button(.Library.tryInstallationAgain, systemImage: "arrow.clockwise") {
                store.clearStoreGameOperation(for: game)
                chooseInstallation()
            }
        }
    }

    private func progressCard(_ progress: StoreGameOperationProgress, pauseReason: String?) -> some View {
        GameDetailCard(pauseReason == nil ? progress.phase.localizedTitle : .Library.paused,
                       symbol: pauseReason == nil ? progress.phase.symbol : "pause.circle.fill") {
            HStack(spacing: 12) {
                if let fraction = progress.clampedFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(BorealDownloadProgressStyle())
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                        .font(.headline.monospacedDigit())
                        .contentTransition(.numericText())
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            let summary = summary(of: progress)
            if !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let pauseReason, !pauseReason.isEmpty {
                Text(verbatim: pauseReason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top) {
                if let rawDetail = progress.rawDetail {
                    DisclosureGroup {
                        Text(verbatim: rawDetail)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } label: {
                        Text(.Library.technicalDetails)
                    }
                    .font(.callout)
                }
                Spacer(minLength: 12)
                if operation.isCancellable {
                    Button(.Library.pause, systemImage: "pause.fill") { store.cancelStoreGameOperation(game) }
                        .help(Text(.Library.pauseHelp))
                } else if operation.isResumable {
                    Button(.Library.removeFromQueue, role: .destructive) { store.clearStoreGameOperation(for: game) }
                    Button(.Library.resume, systemImage: "play.fill") { store.resumeStoreGameOperation(game) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func summary(of progress: StoreGameOperationProgress) -> String {
        var values: [String] = []
        if let transferred = progress.transferredBytes, let total = progress.totalBytes {
            values.append("\(StoreGameOperationProgress.byteCountString(transferred)) / \(StoreGameOperationProgress.byteCountString(total))")
        } else if let transferred = progress.transferred, let total = progress.total {
            values.append("\(transferred) / \(total)")
        } else if let total = progress.total {
            values.append(total)
        }
        if let rate = progress.transferRate { values.append(rate) }
        if let remaining = progress.estimatedTimeRemaining {
            values.append(String(localized: .Library.timeRemaining(remaining)))
        } else if let bytes = progress.remainingBytes, bytes > 0,
                  let speed = progress.networkBytesPerSecond, speed > 0 {
            values.append(String(localized: .Library.timeRemaining(GameDurationText.string(max(1, Double(bytes) / speed)))))
        }
        return values.joined(separator: " · ")
    }
}
