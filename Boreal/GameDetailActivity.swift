import Charts
import SwiftUI

enum GameActivityPeriod: Int, CaseIterable, Identifiable {
    case week = 7, month = 30, quarter = 90, year = 364

    var id: Int { rawValue }

    /// Days are unreadable over a longer period, so those are shown by week.
    var bucketLength: Int { self == .week || self == .month ? 1 : 7 }

    var title: LocalizedStringResource {
        switch self {
        case .week: .Library.periodWeek
        case .month: .Library.periodMonth
        case .quarter: .Library.periodQuarter
        case .year: .Library.periodYear
        }
    }
}

/// Playtime of one day or of seven days in a row.
struct GameActivityBucket: Identifiable, Equatable {
    let start: Date
    let end: Date
    let duration: TimeInterval

    var id: Date { start }

    /// Groups from the newest day backwards, so the last bucket is always complete.
    static func buckets(from days: [GameActivityDay], period: GameActivityPeriod) -> [GameActivityBucket] {
        let days = Array(days.suffix(period.rawValue))
        let length = period.bucketLength
        let firstLength = days.count % length
        var start = days.startIndex
        var buckets: [GameActivityBucket] = []
        while start < days.endIndex {
            let count = buckets.isEmpty && firstLength > 0 ? firstLength : length
            let slice = days[start..<min(start + count, days.endIndex)]
            buckets.append(GameActivityBucket(
                start: slice[slice.startIndex].date,
                end: slice[slice.endIndex - 1].date,
                duration: slice.reduce(0) { $0 + $1.duration }
            ))
            start = slice.endIndex
        }
        return buckets
    }
}

/// Playtime recorded by Boreal: totals, a chart, a calendar and the sessions.
struct GameDetailActivity: View {
    @Environment(BorealStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: StoreLibraryGame
    let width: CGFloat

    @State private var period: GameActivityPeriod = .month
    @State private var selectedDate: Date?
    @State private var showsAllSessions = false

    var body: some View {
        // Only a running session changes every second.
        if store.activePlaySessionStart(for: game) != nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in dashboard(at: context.date) }
        } else {
            dashboard(at: .now)
        }
    }

    private func dashboard(at date: Date) -> some View {
        let sessions = sessions
        return VStack(alignment: .leading, spacing: 16) {
            if sessions.isEmpty {
                emptyState
            } else {
                let statistics = GameActivityStatistics(sessions: sessions, now: date, heatmapDayCount: GameActivityPeriod.year.rawValue)
                GameDetailStatStrip(stats: stats(statistics, sessionCount: sessions.count), width: width)
                if width >= 900 {
                    HStack(alignment: .top, spacing: 16) {
                        chart(statistics)
                        heatmap(statistics).frame(width: 340)
                    }
                } else {
                    chart(statistics)
                    heatmap(statistics)
                }
                history(sessions)
            }
            GameActivitySourceCard(game: game)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sessions: [GamePlaySession] {
        var sessions = game.completedPlaySessions
        if var active = game.activePlaySession, let elapsed = store.activePlaySessionElapsed(for: game) {
            active.measuredDurationSeconds = elapsed
            if active.meetsRecordingMinimum { sessions.append(active) }
        }
        return sessions
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(.Library.noActivityTitle, systemImage: "clock")
        } description: {
            Text(.Library.noSessionsDescription)
            let playtime = store.totalPlaytime(for: game)
            if playtime > 0 { Text(.Library.playtimeFromStore(GameDurationText.string(playtime))) }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    // MARK: Totals

    private func stats(_ statistics: GameActivityStatistics, sessionCount: Int) -> [GameDetailStat] {
        [
            GameDetailStat(
                id: "total",
                title: .Library.totalPlaytime,
                value: GameDurationText.string(store.totalPlaytime(for: game)),
                caption: game.lastPlayed.map { String(localized: .Library.lastPlayedValue($0.formatted(.relative(presentation: .named)))) },
                symbol: "clock"
            ),
            GameDetailStat(
                id: "week",
                title: .Library.thisWeek,
                value: GameDurationText.string(statistics.thisWeek),
                caption: "\(String(localized: .Library.lastWeek)): \(GameDurationText.string(statistics.lastWeek))",
                symbol: "calendar"
            ),
            GameDetailStat(
                id: "sessions",
                title: .Library.sessions,
                value: sessionCount.formatted(),
                caption: "\(String(localized: .Library.averageSession)): \(GameDurationText.string(statistics.averageSession))",
                symbol: "gamecontroller"
            ),
            GameDetailStat(
                id: "longest",
                title: .Library.longestSession,
                value: GameDurationText.string(statistics.longestSession),
                symbol: "trophy"
            ),
        ]
    }

    // MARK: Chart

    private func chart(_ statistics: GameActivityStatistics) -> some View {
        let buckets = GameActivityBucket.buckets(from: statistics.days, period: period)
        let selected = selectedDate.flatMap { date in
            buckets.last { $0.start <= date }
        }
        return GameDetailCard(.Library.playtimeOverTime, symbol: "chart.bar") {
            Picker(selection: $period) {
                ForEach(GameActivityPeriod.allCases) { period in Text(period.title).tag(period) }
            } label: {
                Text(.Library.period)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Chart(buckets) { bucket in
                BarMark(
                    x: .value(.Library.date, bucket.start, unit: period.bucketLength == 1 ? .day : .weekOfYear),
                    y: .value(.Library.minutes, bucket.duration / 60)
                )
                .foregroundStyle(Color.accentColor.opacity(selected == nil || selected == bucket ? 1 : 0.45))
                .cornerRadius(3)
                .accessibilityLabel(Text(verbatim: dateLabel(bucket)))
                .accessibilityValue(Text(verbatim: GameDurationText.string(bucket.duration)))
            }
            .chartXSelection(value: $selectedDate)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let minutes = value.as(Double.self) { Text(verbatim: GameDurationText.string(minutes * 60)) }
                    }
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
            .frame(height: 170)
            .onChange(of: period) { selectedDate = nil }
            // A fixed line keeps the chart still while the pointer moves over it.
            Text(verbatim: selected.map { "\(dateLabel($0)): \(GameDurationText.string($0.duration))" }
                ?? String(localized: .Library.periodTotal(GameDurationText.string(buckets.reduce(0) { $0 + $1.duration }))))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func dateLabel(_ bucket: GameActivityBucket) -> String {
        let start = bucket.start.formatted(date: .abbreviated, time: .omitted)
        return bucket.start == bucket.end ? start : "\(start) – \(bucket.end.formatted(date: .abbreviated, time: .omitted))"
    }

    // MARK: Calendar

    private func heatmap(_ statistics: GameActivityStatistics) -> some View {
        let days = Array(statistics.days.suffix(84))
        let maximum = days.map(\.duration).max() ?? 0
        return GameDetailCard(.Library.activityHeatmap, symbol: "square.grid.3x3") {
            // Twelve columns are consecutive weeks, read from top to bottom.
            HStack(spacing: 4) {
                ForEach(0..<12, id: \.self) { week in
                    VStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { index in
                            let day = days[week * 7 + index]
                            let date = day.date.formatted(date: .abbreviated, time: .omitted)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(heatmapColor(day.duration, maximum: maximum))
                                .frame(maxWidth: .infinity)
                                .frame(height: 18)
                                .help(Text(verbatim: "\(date): \(GameDurationText.string(day.duration))"))
                                .accessibilityLabel(Text(verbatim: date))
                                .accessibilityValue(Text(verbatim: GameDurationText.string(day.duration)))
                        }
                    }
                }
            }
            HStack {
                Text(verbatim: days.first?.date.formatted(.dateTime.day().month(.abbreviated)) ?? "")
                Spacer()
                Text(verbatim: days.last?.date.formatted(.dateTime.day().month(.abbreviated)) ?? "")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Text(.Library.noActivity)
                ForEach(0..<4, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(heatmapColor(Double(level), maximum: 3))
                        .frame(width: 11, height: 11)
                }
                Text(.Library.moreActivity)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    private func heatmapColor(_ duration: TimeInterval, maximum: TimeInterval) -> Color {
        guard duration > 0, maximum > 0 else { return .secondary.opacity(0.12) }
        return .accentColor.opacity(0.25 + min(1, max(0.2, duration / maximum)) * 0.75)
    }

    // MARK: Sessions

    private func history(_ sessions: [GamePlaySession]) -> some View {
        let sorted = sessions.sorted { $0.startedAt > $1.startedAt }
        return GameDetailCard(.Library.sessionHistory, symbol: "list.bullet") {
            VStack(spacing: 0) {
                ForEach(showsAllSessions ? sorted : Array(sorted.prefix(5))) { session in
                    if session.id != sorted.first?.id { Divider() }
                    sessionRow(session)
                }
            }
            if sorted.count > 5 {
                Button(showsAllSessions ? .Library.showRecentSessions : .Library.showAllSessions) {
                    withAnimation(BorealMotionEnvironment(reduceMotion: reduceMotion).stateChange) { showsAllSessions.toggle() }
                }
                .buttonStyle(.link)
            }
        }
    }

    private func sessionRow(_ session: GamePlaySession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: session.startedAt.formatted(date: .abbreviated, time: .omitted))
                Text(verbatim: "\(session.startedAt.formatted(date: .omitted, time: .shortened)) – \(session.isActive ? "…" : session.endedAt?.formatted(date: .omitted, time: .shortened) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if session.isActive {
                Label(.Library.playingNow, systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }
            Text(verbatim: GameDurationText.string(session.duration))
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.callout)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// Where the numbers come from, with the import for GOG games.
private struct GameActivitySourceCard: View {
    @Environment(BorealStore.self) private var store
    let game: StoreLibraryGame

    @State private var isImporting = false
    @State private var didImport = false
    @State private var importError: String?

    var body: some View {
        GameDetailCard(.Library.trackedByBoreal, symbol: "info.circle") {
            Text(.Library.activityTrackingDescription)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup {
                Text(.Library.activityTrackingDetails)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            } label: {
                Text(.Library.learnMore)
            }
            if game.provider == .gog {
                Divider()
                Text(LocalizedStringResource(
                    "gogPlaytimeImportDescription",
                    defaultValue: "Imports GOG’s reported total playtime using an unofficial endpoint. Individual sessions are not imported, and Boreal does not send its playtime to GOG.",
                    table: "Library"
                ))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        Task { await importPlaytime() }
                    } label: {
                        Label(
                            LocalizedStringResource("importGOGPlaytime", defaultValue: "Import playtime from GOG", table: "Library"),
                            systemImage: "arrow.down.circle"
                        )
                    }
                    .disabled(isImporting)
                    if isImporting { ProgressView().controlSize(.small) }
                    if didImport {
                        Label(
                            LocalizedStringResource("gogPlaytimeImported", defaultValue: "GOG account playtime imported", table: "Library"),
                            systemImage: "checkmark.circle.fill"
                        )
                        .foregroundStyle(.green)
                    }
                    if let importError {
                        Label { Text(verbatim: importError) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    }
                }
            }
        }
        .font(.callout)
    }

    private func importPlaytime() async {
        guard !isImporting else { return }
        isImporting = true
        didImport = false
        importError = nil
        defer { isImporting = false }
        do {
            _ = try await store.importGOGPlaytime(for: game)
            didImport = true
        } catch {
            importError = SecretRedactor.redact(error.localizedDescription)
        }
    }
}
