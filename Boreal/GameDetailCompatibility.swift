import SwiftUI

/// Answers in this order: does the game work on a Mac, what has to be done
/// before launch, and how Boreal will start it.
struct GameDetailCompatibility: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame
    let application: WindowsApplication?
    let environment: WindowsEnvironment?
    let discoveryGame: AppleGamingWikiGame?
    let rating: CompatibilityRating
    let readiness: GameReadiness
    let isAnalyzing: Bool
    let width: CGFloat
    let analyzeAgain: () -> Void
    let configure: () -> Void

    @State private var showsReasons = false
    @State private var showsComponents = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            verdict
            if let application {
                attention(for: application)
                launchPlan(for: application)
                if let environment, !store.isCheckingComponents(of: application) { components(in: environment, application: application) }
                if !application.isInstallerOnly,
                   store.compatibilityProfile(for: application).temporalUpscaling.optiScaler.frameGenerationEnabled {
                    FrameGenerationStatusView(applicationID: application.id)
                }
            } else if discoveryGame == nil {
                Label(.Library.compatibilityAfterInstallation, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Verdict

    private var verdict: some View {
        GameDetailCard(.Library.macCompatibility, symbol: "checkmark.shield") {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: rating.symbol)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(rating.tint)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(rating.localizedTitle).font(.title2.weight(.semibold))
                    Text(rating.explanation).foregroundStyle(.secondary)
                    Text(verbatim: source).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let discoveryGame, discoveryGame.isTested {
                Divider()
                ForEach(discoveryGame.availableRatings, id: \.title) { entry in
                    HStack {
                        Text(entry.localizedTitle)
                        Spacer(minLength: 12)
                        Label { Text(entry.rating.localizedDisplayName) } icon: { Image(systemName: entry.rating.symbol).foregroundStyle(entry.rating.color) }
                            .fontWeight(.medium)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
            }
            if let url = sourceURL {
                Link(destination: url) { Label(.Library.openReports, systemImage: "arrow.up.right.square") }
                    .font(.callout)
            }
        }
    }

    private var sourceURL: URL? {
        if let discoveryGame { return URL(string: discoveryGame.pageURL) }
        return game.compatibility?.sourceURL.flatMap(URL.init(string:))
    }

    private var source: String {
        guard discoveryGame == nil else { return String(localized: .Library.basedOnAppleGamingWiki) }
        guard let profile = game.compatibility else { return String(localized: .Library.noCompatibilityResult) }
        var parts = [profile.source.rawValue, String(localized: profile.tier.localizedTitle)]
        if let score = profile.scoreText { parts.append(score) }
        if let confidence = profile.confidence {
            parts.append("\(localizedConfidence(confidence)) \(String(localized: .Compatibility.confidence))")
        }
        if profile.reportCount > 0 { parts.append(String(localized: .Library.communityReports(profile.reportCount))) }
        if let trending = profile.trendingTier, trending != profile.tier {
            parts.append("\(String(localized: .Compatibility.trending)): \(String(localized: trending.localizedTitle))")
        }
        if let date = profile.sourceUpdatedAt {
            parts.append("\(String(localized: .Compatibility.updated)) \(date.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }

    private func localizedConfidence(_ confidence: String) -> String {
        switch confidence.lowercased() {
        case "high", "strong", "good": String(localized: .Compatibility.highConfidence)
        case "medium", "moderate": String(localized: .Compatibility.mediumConfidence)
        case "low", "weak", "inadequate": String(localized: .Compatibility.lowConfidence)
        default: confidence.capitalized
        }
    }

    // MARK: Before launch

    /// Missing components and known issues together, and nothing at all when there are none.
    @ViewBuilder private func attention(for application: WindowsApplication) -> some View {
        let missing = store.isCheckingComponents(of: application) ? [] : statuses(for: application).filter { $0.recommendation == .required && !$0.state.satisfiesDependency }
        let warnings = store.lastCompatibilityResolutions[application.id]?.warnings ?? []
        if !missing.isEmpty || !warnings.isEmpty {
            GameDetailCard(.Library.beforeLaunchTitle, symbol: "exclamationmark.triangle") {
                ForEach(missing) { status in
                    GameDependencyRow(status: status, environmentID: application.environmentID)
                }
                if !missing.isEmpty, !warnings.isEmpty { Divider() }
                ForEach(warnings) { warning in
                    explanation(Text(verbatim: warning.title), detail: Text(verbatim: warning.detail),
                                symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
            }
        }
    }

    // MARK: Launch plan

    private func launchPlan(for application: WindowsApplication) -> some View {
        let profile = application.resolvedCompatibilityProfile
        let resolution = store.lastCompatibilityResolutions[application.id]
        let backend = resolution?.recommendedGraphicsStack.backend ?? profile.graphicsBackend
        let backendSource = resolution?.recommendedGraphicsStack.source
            ?? (profile.graphicsBackend == .automatic ? .runtimeCapabilities : .userProfile)
        let prefix = resolution?.recommendedPrefixMode ?? profile.prefixMode ?? .wow64
        let usesVirtualDesktop = profile.overlayCompatibleFullscreen
        let upscaling = profile.temporalUpscaling.mode
        let columns = width >= 900 ? 4 : (width >= 640 ? 3 : (width >= 400 ? 2 : 1))
        return GameDetailCard(.Library.launchPlanTitle, symbol: "slider.horizontal.3", actionTitle: .Library.changeSettings, action: configure) {
            HStack(spacing: 8) {
                Label { Text(readiness.title) } icon: { Image(systemName: readiness.symbol).foregroundStyle(readiness.tint) }
                    .font(.callout.weight(.semibold))
                Text(.Library.launchPlanDescription).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading), count: columns),
                alignment: .leading,
                spacing: 16
            ) {
                planItem(.Library.graphics, value: backend.displayName, source: backendSource.localizedLabel, symbol: "display")
                GameAPIMenu(application: application, detectedAPI: resolution?.detectedDirectX.api)
                planItem(
                    .Library.runtime,
                    value: environment?.runtime ?? String(localized: .Library.notConfigured),
                    source: resolution?.runtimeRecommendation.runtimeID == nil ? .Library.sourceCurrentEnvironment : .Library.sourceAutomatic,
                    symbol: "shippingbox"
                )
                planItem(
                    .Library.windowsVersion,
                    value: (resolution?.recommendedWindowsVersion ?? profile.windowsVersion).displayName,
                    source: .Library.sourceCurrentProfile,
                    symbol: "window.ceiling"
                )
                planItem(
                    .Library.prefix,
                    value: prefix.displayName,
                    source: profile.prefixMode == nil ? .Library.sourceAutomatic : .Library.sourceManual,
                    symbol: "externaldrive"
                )
                planItem(
                    .Library.displayMode,
                    value: String(localized: usesVirtualDesktop ? .Library.virtualDesktop : .Library.directLaunch),
                    source: usesVirtualDesktop ? .Library.overlayAvailable : .Library.overlayUnavailable,
                    symbol: "rectangle.on.rectangle"
                )
                planItem(
                    .Library.upscaling,
                    value: upscaling == .disabled ? String(localized: .Library.off) : upscaling.displayName,
                    source: .Library.sourceCurrentProfile,
                    symbol: "arrow.up.left.and.arrow.down.right"
                )
            }
            Divider()
            if let resolution {
                DisclosureGroup(isExpanded: $showsReasons) {
                    VStack(alignment: .leading, spacing: 12) { reasons(resolution) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                } label: {
                    Text(.Library.whyThisConfiguration)
                }
            } else if isAnalyzing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(.Library.analyzingCompatibility)
                }
                .foregroundStyle(.secondary)
            } else {
                HStack {
                    Label(.Library.analysisUnavailable, systemImage: "questionmark.circle").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(.Library.retry, systemImage: "arrow.clockwise", action: analyzeAgain)
                }
            }
        }
    }

    @ViewBuilder private func reasons(_ resolution: CompatibilityResolution) -> some View {
        if let api = resolution.detectedDirectX.api {
            explanation(Text(.Library.reasonGameUses(api.displayName)), detail: resolution.detectedDirectX.evidence.first.map { Text(verbatim: $0.detail) })
        }
        explanation(
            Text(.Library.reasonBackend(resolution.recommendedGraphicsStack.backend.displayName)),
            detail: Text(verbatim: resolution.recommendedGraphicsStack.reason)
        )
        explanation(Text(.Library.reasonPrefix(resolution.recommendedPrefixMode.displayName)), detail: Text(.Library.reasonPrefixDetail))
        explanation(Text(.Library.reasonRuntime), detail: Text(verbatim: resolution.runtimeRecommendation.reason))
    }

    private func planItem(_ title: LocalizedStringResource, value: String, source: LocalizedStringResource, symbol: String) -> some View {
        GamePlanItemLabel(title: title, value: value, source: source, symbol: symbol)
            .accessibilityElement(children: .combine)
    }

    private func explanation(_ title: Text, detail: Text?, symbol: String = "checkmark.circle", tint: Color = .secondary) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.callout.weight(.medium))
                if let detail { detail.font(.callout).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Components

    private func statuses(for application: WindowsApplication) -> [RuntimeDependencyStatus] {
        store.dependencyStatuses(for: application.environmentID, application: application)
    }

    private func components(in environment: WindowsEnvironment, application: WindowsApplication) -> some View {
        let statuses = statuses(for: application)
        let readyCount = statuses.filter { $0.state.satisfiesDependency }.count
        return GameDetailCard(.Library.dependenciesTitle, symbol: "square.stack.3d.up") {
            DisclosureGroup(isExpanded: $showsComponents) {
                VStack(alignment: .leading, spacing: 12) {
                    componentGroup(.Library.required, statuses.filter { $0.recommendation == .required }, environment: environment)
                    componentGroup(.Library.recommendedForGame, statuses.filter { $0.recommendation == .recommended }, environment: environment)
                    componentGroup(.Library.optional, statuses.filter { $0.recommendation == .optional }, environment: environment)
                }
                .padding(.top, 10)
            } label: {
                Text(.Library.componentsReady(readyCount, statuses.count))
            }
        }
    }

    @ViewBuilder private func componentGroup(
        _ title: LocalizedStringResource,
        _ statuses: [RuntimeDependencyStatus],
        environment: WindowsEnvironment
    ) -> some View {
        if !statuses.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(statuses) { status in
                GameDependencyRow(status: status, environmentID: environment.id)
            }
        }
    }
}

/// A Windows component with its state and the action that fixes it.
struct GameDependencyRow: View {
    @Environment(BorealStore.self) private var store
    let status: RuntimeDependencyStatus
    let environmentID: UUID

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: status.dependency.displayName)
                if let detail = status.detail {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if status.state == .installing {
                ProgressView().controlSize(.small)
            } else if status.state.satisfiesDependency {
                Text(status.state == .detected ? .Library.detected : .Library.installed)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(status.state == .missing ? .Library.install : .Library.retry) {
                    store.installDependency(status.dependency, for: environmentID)
                }
            }
        }
        .font(.callout)
    }

    private var symbol: String {
        switch status.state {
        case .installed, .externallyInstalled, .detected: "checkmark.circle.fill"
        case .missing: "circle.dashed"
        case .installing: "arrow.down.circle"
        case .failed, .broken: "xmark.circle.fill"
        case .partial: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch status.state {
        case .installed, .externallyInstalled, .detected: .green
        case .missing: status.recommendation == .required ? .orange : .secondary
        case .installing: .accentColor
        case .failed, .broken: .red
        case .partial: .orange
        }
    }
}

private struct GamePlanItemLabel: View {
    let title: LocalizedStringResource
    let value: String
    let source: LocalizedStringResource
    let symbol: String
    var showsMenuIndicator = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(verbatim: value).font(.callout.weight(.semibold)).lineLimit(2)
                    if showsMenuIndicator {
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(source).font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        }
        .contentShape(Rectangle())
    }
}

/// Graphics API of the game, which can be changed right in the launch plan.
private struct GameAPIMenu: View {
    @Environment(BorealStore.self) private var store
    let application: WindowsApplication
    let detectedAPI: GraphicsAPI?

    var body: some View {
        let chosen = explicit(application.resolvedCompatibilityProfile.graphicsAPI)
        let gameProfile = GameGraphicsProfiles.profile(for: application)
        let enforced = explicit(gameProfile?.enforcedAPI)
        let preset = explicit(gameProfile?.defaultAPI)
        let source: LocalizedStringResource = if chosen != nil {
            .Library.sourceManual
        } else if enforced != nil {
            .Library.sourceGameProfile
        } else if detectedAPI != nil {
            .Library.sourceDetected
        } else if preset != nil {
            .Library.sourceGameProfile
        } else {
            .Library.sourceAutomatic
        }
        Menu {
            Picker(selection: Binding(get: { chosen ?? .automatic }, set: select)) {
                Text(.Library.automatic).tag(GraphicsAPI.automatic)
                ForEach(GraphicsAPI.allCases.filter { $0 != .automatic }) { api in
                    Text(verbatim: api.displayName).tag(api)
                }
            } label: {
                Text(.Library.gameAPI)
            }
            .pickerStyle(.inline)
        } label: {
            GamePlanItemLabel(
                title: .Library.gameAPI,
                value: (chosen ?? enforced ?? detectedAPI ?? preset)?.displayName ?? String(localized: .Library.notDetected),
                source: source,
                symbol: "square.3.layers.3d",
                showsMenuIndicator: true
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(application.status == .running || application.status.isBusy)
    }

    private func explicit(_ api: GraphicsAPI?) -> GraphicsAPI? { api == .automatic ? nil : api }

    private func select(_ api: GraphicsAPI) {
        var profile = store.compatibilityProfile(for: application)
        profile.graphicsAPI = api
        store.updateCompatibilityProfile(for: application.id, profile: profile)
    }
}

extension CompatibilityRating {
    var explanation: LocalizedStringResource {
        switch self {
        case .excellent: .Library.ratingExcellentExplanation
        case .good: .Library.ratingGoodExplanation
        case .limited: .Library.ratingLimitedExplanation
        case .unsupported: .Library.ratingUnsupportedExplanation
        case .unknown: .Library.ratingUnknownExplanation
        }
    }
}

extension CompatibilityRecommendationSource {
    var localizedLabel: LocalizedStringResource {
        switch self {
        case .executableImports, .relatedGameFiles: .Library.sourceDetected
        case .gameProfile: .Library.sourceGameProfile
        case .storeMetadata: .Library.sourceStoreMetadata
        case .userProfile: .Library.sourceManual
        case .runtimeCapabilities: .Library.sourceAutomatic
        case .fallback: .Library.sourceFallback
        }
    }
}
