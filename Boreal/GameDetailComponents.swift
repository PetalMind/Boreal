import SwiftUI

/// Sections of a game page, in the order they appear.
enum GameDetailTab: String, CaseIterable {
    case overview, compatibility, activity, installation, additionalContent, cloudSaves, mods, offers

    var title: LocalizedStringResource {
        switch self {
        case .overview: .Library.overviewTab
        case .compatibility: .Library.compatibilityTab
        case .activity: .Library.activityTab
        case .installation: .Library.installationTitle
        case .additionalContent: LocalizedStringResource("Additional content", defaultValue: "Additional content", table: "Library")
        case .cloudSaves: LocalizedStringResource("Cloud Saves", defaultValue: "Cloud Saves", table: "Library")
        case .mods: LocalizedStringResource("Mods", defaultValue: "Mods", table: "Library")
        case .offers: .Library.offersTab
        }
    }
}

/// The one card used by every section of a game page.
struct GameDetailCard<Content: View>: View {
    let title: LocalizedStringResource
    let symbol: String
    let actionTitle: LocalizedStringResource?
    let action: () -> Void
    let content: Content

    init(
        _ title: LocalizedStringResource,
        symbol: String,
        actionTitle: LocalizedStringResource? = nil,
        action: @escaping () -> Void = {},
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.actionTitle = actionTitle
        self.action = action
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let actionTitle {
                    Button(action: action) { Text(actionTitle) }
                        .buttonStyle(.link)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .borealSurface()
    }
}

/// A label and its value on one line.
struct GameDetailFact: View {
    let title: LocalizedStringResource
    let value: Text
    let symbol: String

    init(_ title: LocalizedStringResource, value: String, symbol: String) {
        self.title = title
        self.value = Text(verbatim: value)
        self.symbol = symbol
    }

    init(_ title: LocalizedStringResource, value: LocalizedStringResource, symbol: String) {
        self.title = title
        self.value = Text(value)
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(title, systemImage: symbol)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            value
                .fontWeight(.medium)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct GameDetailStat: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let value: String
    var caption: String?
    let symbol: String
    var tint: Color = .secondary
    /// Opens the section that explains the value.
    var action: (() -> Void)?
}

/// Key numbers in one row.
struct GameDetailStatStrip: View {
    let stats: [GameDetailStat]
    let width: CGFloat

    var body: some View {
        let columns = width >= 660 ? max(stats.count, 1) : (width >= 360 ? 2 : 1)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
            ForEach(stats) { stat in
                if let action = stat.action {
                    Button(action: action) { label(stat) }
                        .buttonStyle(GameDetailStatButtonStyle())
                } else {
                    label(stat)
                        .accessibilityElement(children: .combine)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous))
        .borealSurface()
    }

    private func label(_ stat: GameDetailStat) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: stat.symbol)
                .foregroundStyle(stat.tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(stat.title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: stat.value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let caption = stat.caption {
                    Text(verbatim: caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

private struct GameDetailStatButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : (isHovered ? 0.05 : 0)))
            .onHover { isHovered = $0 }
    }
}

/// A problem or state the user should know about before reading further.
struct GameDetailNotice<Actions: View>: View {
    let title: Text
    let message: Text?
    let symbol: String
    let tint: Color
    let actions: Actions

    init(
        title: Text,
        message: Text? = nil,
        symbol: String,
        tint: Color = .orange,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.message = message
        self.symbol = symbol
        self.tint = tint
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                title.font(.callout.weight(.semibold))
                if let message {
                    message
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BorealRadius.surface, style: .continuous)
                .strokeBorder(tint.opacity(0.25))
                .allowsHitTesting(false)
        }
    }
}

/// A short fact shown on top of the header artwork.
struct GameDetailPill: View {
    let title: Text
    let symbol: String
    var tint: Color = .white

    var body: some View {
        Label { title } icon: { Image(systemName: symbol) }
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.white.opacity(0.12), in: Capsule())
    }
}

/// Why the last launch failed, for every kind of game page. The repair card needs
/// a diagnosis, so until there is one this shows what the launch reported.
struct GameLaunchProblemView: View {
    @Environment(BorealStore.self) private var store
    let application: WindowsApplication
    let showDetails: () -> Void

    var body: some View {
        if store.lastLaunchDiagnoses[application.id] != nil {
            LaunchFailureCard(application: application, showDetails: showDetails)
        } else {
            GameDetailNotice(
                title: Text(.Library.launchFailedTitle(application.name)),
                message: Text(.Library.launchFailedMessage),
                symbol: "exclamationmark.triangle.fill"
            ) {
                if let detail = application.lastErrorDetail {
                    DisclosureGroup {
                        Text(verbatim: detail)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        Text(.Library.technicalDetails)
                    }
                    .font(.callout)
                }
                Button(.Library.retry, systemImage: "arrow.clockwise") { store.retry(application.id) }
            }
            // Diagnoses are not saved; the log of the last session still is.
            .task(id: application.id) { _ = await store.diagnoseLaunchFailure(for: application.id) }
        }
    }
}

extension BorealStore {
    /// A repair changes the status of the application, but its progress stays visible.
    func showsLaunchProblem(for application: WindowsApplication) -> Bool {
        application.status == .needsAttention || launchRepairs.contains(application.id)
    }
}

extension CompatibilityRating {
    var tint: Color {
        switch self {
        case .excellent: .green
        case .good: .teal
        case .limited: .orange
        case .unsupported: .red
        case .unknown: .secondary
        }
    }
}

/// Whether this Mac is ready to start the game.
enum GameReadiness {
    case notConfigured, ready, preparing, needsAttention, unavailable

    init(application: WindowsApplication?, environment: WindowsEnvironment?, missingRequiredComponents: Bool) {
        guard let application, environment != nil else {
            self = .notConfigured
            return
        }
        switch application.status {
        case .unavailable: self = .unavailable
        case .needsAttention: self = .needsAttention
        case .preparing, .starting, .installing: self = .preparing
        case .ready, .running: self = missingRequiredComponents ? .needsAttention : .ready
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .notConfigured: .Library.notConfigured
        case .ready: .Library.readinessReady
        case .preparing: .Library.preparing
        case .needsAttention: .Library.requiresAttention
        case .unavailable: .Library.unavailable
        }
    }

    var symbol: String {
        switch self {
        case .notConfigured: "circle.dashed"
        case .ready: "checkmark.circle.fill"
        case .preparing: "arrow.triangle.2.circlepath"
        case .needsAttention: "exclamationmark.triangle.fill"
        case .unavailable: "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .notConfigured: .secondary
        case .ready: .green
        case .preparing: .blue
        case .needsAttention: .orange
        case .unavailable: .red
        }
    }
}

enum GameDurationText {
    static func string(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let hoursUnit = String(localized: .Library.hoursShort)
        let minutesUnit = String(localized: .Library.minutesShort)
        if hours > 0 { return String(format: "%d %@ %02d %@", hours, hoursUnit, minutes, minutesUnit) }
        if minutes > 0 { return "\(minutes) \(minutesUnit)" }
        return "\(seconds) \(String(localized: .Library.secondsShort))"
    }
}

extension BorealStore {
    /// Store-reported time and time recorded by Boreal describe the same sessions, so the larger one wins.
    func totalPlaytime(for game: StoreLibraryGame) -> TimeInterval {
        let reported = TimeInterval(game.playtimeMinutes * 60)
        let active = activePlaySessionElapsed(for: game) ?? 0
        guard active >= GamePlaySession.minimumRecordedDuration else { return max(reported, game.measuredPlaytime) }
        return max(reported, game.completedPlaySessions.reduce(0) { $0 + $1.duration }) + active
    }
}
