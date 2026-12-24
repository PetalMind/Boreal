import Charts
import SwiftUI

/// Current store offers and the price history of a Discovery game.
struct GameDetailOffers: View {
    @Environment(BorealStore.self) private var store
    @AppStorage(ITADPriceService.apiKeyDefaultsKey) private var apiKey = ""
    @AppStorage(ITADPriceService.countryCodeDefaultsKey) private var countryCode = "PL"
    let game: AppleGamingWikiGame

    @State private var range: DiscoveryPriceHistoryRange = .threeMonths
    @State private var history: [ITADPriceHistoryPoint] = []
    @State private var isLoadingHistory = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            offers
            priceHistory
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(game.id)|\(range.rawValue)|\(apiKey)|\(countryCode)") {
            isLoadingHistory = true
            await store.ensureDiscoveryOffers(for: game)
            let points = await store.loadDiscoveryPriceHistory(for: game, since: range.since) ?? []
            guard !Task.isCancelled else { return }
            history = points.sorted { $0.timestamp < $1.timestamp }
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
                        if let quality = summary.dealQuality {
                            Label { Text(quality.localizedTitle) } icon: {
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
                Text(ITADPriceService.isConfigured ? .Library.priceDataUnavailable : .Library.priceAPIKeyForOffers)
                    .foregroundStyle(.secondary)
            }
            Text(.Library.offerLinksByItad).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func row(_ offer: ITADOffer) -> some View {
        let details = (offer.platforms.map(\.name) + offer.drm.map(\.name)).joined(separator: " · ")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: offer.shop.name).fontWeight(.semibold)
                if !details.isEmpty {
                    Text(verbatim: details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                    Text(range.localizedTitle).tag(range)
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
                // A price stays the same until the next change, hence the steps.
                Chart(history) { point in
                    LineMark(
                        x: .value(.Library.date, point.timestamp),
                        y: .value(.Library.price, point.deal.price.amount)
                    )
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(by: .value(.Library.store, point.shop.name))
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 220)
            }
            Text(.Library.historyByItad).font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension DiscoveryPriceHistoryRange {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .threeMonths: .Library.periodThreeMonths
        case .sixMonths: .Library.periodSixMonths
        case .year: .Library.periodYear
        case .all: .Library.periodAll
        }
    }
}

extension DiscoveryDealQuality {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .great: .Library.dealGreat
        case .nearHistoricalLow: .Library.dealNearLow
        case .average: .Library.dealAverage
        case .poor: .Library.dealPoor
        }
    }

    var tint: Color {
        switch self {
        case .great, .nearHistoricalLow: .green
        case .average: .secondary
        case .poor: .orange
        }
    }
}
