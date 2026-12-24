import Charts
import SwiftUI

/// Current store offers and the price history of a Discovery game.
struct GameDetailOffers: View {
    @Environment(BorealStore.self) private var store
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var countryCode = ""
    @State private var credentials = ITADCredentials.shared
    let game: AppleGamingWikiGame

    @State private var range: DiscoveryPriceHistoryRange = .threeMonths
    @State private var history: [PriceHistoryStep] = []
    @State private var selectedDate: Date?
    @State private var isLoadingHistory = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            offers
            priceHistory
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(game.id)|\(range.rawValue)|\(credentials.apiKey)|\(countryCode)") {
            isLoadingHistory = true
            await store.ensureDiscoveryOffers(for: game)
            let points = await store.loadDiscoveryPriceHistory(for: game, since: range.since) ?? []
            guard !Task.isCancelled else { return }
            history = PriceHistoryStep.lowestPrices(in: points)
            isLoadingHistory = false
        }
    }

    private var offers: some View {
        GameDetailCard(.Library.offersTitle, symbol: "tag") {
            if let summary = store.discoveryPriceSummary(for: game) {
                if summary.historicalLow != nil || summary.dealQuality != nil {
                    HStack(spacing: 16) {
                        if let low = summary.historicalLow {
                            Label {
                                Text(.Library.historicalLowValue(low.price.formatted, low.timestamp.formatted(date: .abbreviated, time: .omitted)))
                            } icon: {
                                Image(systemName: "chart.line.downtrend.xyaxis")
                            }
                            .foregroundStyle(.secondary)
                        }
                        if summary.isAtHistoricalLow {
                            Label("Lowest price ever", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if let quality = summary.dealQuality {
                            Label { Text(verbatim: quality.title) } icon: {
                                Image(systemName: quality.symbol).foregroundStyle(quality.tint)
                            }
                        }
                    }
                    Divider()
                }
                let offers = (summary.offers.isEmpty ? summary.bestOffer.map { [$0] } ?? [] : summary.offers)
                    .sorted { $0.price.amount < $1.price.amount }
                if offers.isEmpty {
                    Text(.Library.noCurrentOffers).foregroundStyle(.secondary)
                }
                ForEach(offers) { offer in
                    if offer.id != offers.first?.id { Divider() }
                    row(offer)
                }
            } else if store.isDiscoveryPriceLoading(for: game) {
                ProgressView(.Library.loadingOffers)
            } else {
                issue
            }
            Text(.Library.offerLinksByItad).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    /// Says why there is no price, and offers to ask again when that can help.
    private var issue: some View {
        let issue = store.discoveryPriceIssues[game.id] ?? (ITADPriceService.isConfigured ? .unavailable : .missingKey)
        return HStack(spacing: 12) {
            Text(verbatim: issue.message).foregroundStyle(.secondary)
            if !issue.isLasting {
                Button("Try again") { Task { await store.retryDiscoveryPrice(for: game) } }
            }
        }
    }

    private func row(_ offer: ITADOffer) -> some View {
        let details = (offer.platforms.map(\.name) + offer.drm.map(\.name)).joined(separator: " · ")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: offer.shop.name).fontWeight(.semibold)
                if !details.isEmpty {
                    Text(verbatim: details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let voucher = offer.voucher, !voucher.isEmpty {
                    Label("Price with code \(voucher)", systemImage: "ticket")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let expiry = offer.expiry, expiry > .now {
                    Text("Ends \(expiry.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if let discount = offer.discountLabel {
                Text(verbatim: discount)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.12), in: Capsule())
            }
            Text(verbatim: offer.price.formatted).font(.headline).monospacedDigit()
            if let url = URL(string: offer.url) {
                Link(.Library.viewOffer, destination: url)
            }
        }
    }

    private var priceHistory: some View {
        GameDetailCard(.Library.priceHistoryTitle, symbol: "chart.xyaxis.line") {
            Picker(selection: $range) {
                ForEach(DiscoveryPriceHistoryRange.allCases, id: \.self) { range in
                    Text(verbatim: range.title).tag(range)
                }
            } label: {
                Text(.Library.period)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if isLoadingHistory {
                ProgressView(.Library.loadingPriceHistory).frame(maxWidth: .infinity, minHeight: 220)
            } else if history.isEmpty {
                Text(.Library.noPriceHistory)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                chart
            }
            Text(.Library.historyByItad).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// One line for the lowest price anywhere; a line per shop hid the answer.
    private var chart: some View {
        Chart {
            ForEach(history) { step in
                LineMark(
                    x: .value(.Library.date, step.date),
                    y: .value(.Library.price, step.price.amount)
                )
                // A price holds until the shop changes it.
                .interpolationMethod(.stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(step.date.formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue("\(step.price.formatted), \(step.shopName)")
            }
            if let selected = selectedStep {
                RuleMark(x: .value(.Library.date, selected.date))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: selected.price.formatted).font(.callout.weight(.semibold))
                            Text(verbatim: selected.shopName).foregroundStyle(.secondary)
                            Text(selected.date, format: .dateTime.day().month().year()).foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BorealRadius.control))
                    }
            }
        }
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let amount = value.as(Double.self), let currency = history.first?.price.currency {
                        Text(verbatim: ITADPrice(amount: amount, amountInt: nil, currency: currency).formatted)
                    }
                }
            }
        }
        .frame(height: 220)
    }

    private var selectedStep: PriceHistoryStep? {
        selectedDate.flatMap { date in history.last { $0.date <= date } }
    }
}

extension DiscoveryDealQuality {
    var tint: Color {
        switch self {
        case .great, .nearHistoricalLow: .green
        case .average: .secondary
        case .poor: .orange
        }
    }
}
