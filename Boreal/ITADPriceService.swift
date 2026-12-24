import Foundation

nonisolated struct ITADPrice: Codable, Hashable, Sendable {
    let amount: Double
    let amountInt: Int?
    let currency: String

    var formatted: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = .current
        return formatter.string(from: amount as NSNumber) ?? "\(amount) \(currency)"
    }
}

nonisolated struct ITADShop: Codable, Hashable, Sendable {
    let id: Int
    let name: String
}

nonisolated struct ITADNamedValue: Codable, Hashable, Sendable {
    let id: Int
    let name: String
}

nonisolated struct ITADOffer: Codable, Hashable, Sendable, Identifiable {
    let shop: ITADShop
    let price: ITADPrice
    let regular: ITADPrice?
    let cut: Int?
    let storeLow: ITADPrice?
    let drm: [ITADNamedValue]
    let platforms: [ITADNamedValue]
    let timestamp: Date
    let expiry: Date?
    /// The price only applies with this code entered in the shop.
    let voucher: String?
    let url: String

    var id: String { "\(shop.id)-\(url)" }
    var discountLabel: String? { cut.map { "-\($0)%" }.flatMap { $0 == "-0%" ? nil : $0 } }
}

nonisolated struct ITADHistoricalDeal: Codable, Hashable, Sendable {
    let shop: ITADShop
    let price: ITADPrice
    let regular: ITADPrice?
    let cut: Int?
    let timestamp: Date
}

/// One price change in one shop. The shop stopped selling the game when `deal`
/// is missing.
nonisolated struct ITADPriceHistoryPoint: Codable, Hashable, Sendable {
    struct Deal: Codable, Hashable, Sendable {
        let price: ITADPrice
        let regular: ITADPrice?
        let cut: Int?
    }

    let timestamp: Date
    let shop: ITADShop
    let deal: Deal?
}

/// The lowest price across all shops from `date` until the next step.
nonisolated struct PriceHistoryStep: Hashable, Sendable, Identifiable {
    let date: Date
    let price: ITADPrice
    let shopName: String

    var id: Date { date }

    static func lowestPrices(in points: [ITADPriceHistoryPoint], until end: Date = .now) -> [PriceHistoryStep] {
        let sorted = points.sorted { $0.timestamp < $1.timestamp }
        // Amounts in different currencies cannot share one line.
        guard let currency = sorted.last(where: { $0.deal != nil })?.deal?.price.currency else { return [] }
        var offers: [Int: (price: ITADPrice, shop: String)] = [:]
        var steps: [PriceHistoryStep] = []
        for (index, point) in sorted.enumerated() {
            if let price = point.deal?.price, price.currency == currency {
                offers[point.shop.id] = (price, point.shop.name)
            } else {
                offers[point.shop.id] = nil
            }
            // Shops often change prices in the same moment.
            if index + 1 < sorted.count, sorted[index + 1].timestamp == point.timestamp { continue }
            guard let best = offers.values.min(by: { ($0.price.amount, $0.shop) < ($1.price.amount, $1.shop) }) else { continue }
            guard steps.last?.price.amount != best.price.amount || steps.last?.shopName != best.shop else { continue }
            steps.append(PriceHistoryStep(date: point.timestamp, price: best.price, shopName: best.shop))
        }
        if let last = steps.last, last.date < end {
            steps.append(PriceHistoryStep(date: end, price: last.price, shopName: last.shopName))
        }
        return steps
    }
}

/// A review score collected by IsThereAnyDeal, for example from OpenCritic.
nonisolated struct ITADReview: Codable, Hashable, Sendable {
    let score: Int?
    let source: String
    let count: Int?
    let url: String
}

/// Why there is no price for a game.
nonisolated enum DiscoveryPriceIssue: Error, Hashable, Sendable {
    case missingKey
    case invalidKey
    case rateLimited
    case unavailable
    case notListed

    /// Asking again gives the same answer until the key or the country changes.
    var isLasting: Bool { [.missingKey, .invalidKey, .notListed].contains(self) }

    var message: String {
        switch self {
        case .missingKey: String(localized: "Add an IsThereAnyDeal API key in Settings to load prices.")
        case .invalidKey: String(localized: "IsThereAnyDeal rejected the API key. Check it in Settings.")
        case .rateLimited: String(localized: "IsThereAnyDeal is limiting requests. Try again in a few minutes.")
        case .unavailable: String(localized: "IsThereAnyDeal could not be reached.")
        case .notListed: String(localized: "IsThereAnyDeal does not track prices for this game.")
        }
    }
}

nonisolated struct DiscoveryPriceSummary: Codable, Hashable, Sendable {
    let itadGameID: String
    var bestOffer: ITADOffer?
    var historicalLow: ITADHistoricalDeal?
    var offers: [ITADOffer] = []
    let fetchedAt: Date

    static let lifetime: TimeInterval = 3 * 60 * 60

    func isFresh(at date: Date = .now) -> Bool { date.timeIntervalSince(fetchedAt) < Self.lifetime }

    /// The current offer equals or beats every price recorded so far.
    var isAtHistoricalLow: Bool {
        guard let current = bestOffer, let low = historicalLow,
              current.price.currency == low.price.currency else { return false }
        return current.price.amount <= low.price.amount && (current.cut ?? 0) > 0
    }

    var dealQuality: DiscoveryDealQuality? {
        guard let current = bestOffer?.price,
              let low = historicalLow?.price,
              current.currency == low.currency,
              low.amount > 0 else { return nil }
        switch current.amount / low.amount {
        case ...1.10: return .great
        case ...1.35: return .nearHistoricalLow
        case ...2.0: return .average
        default: return .poor
        }
    }
}

nonisolated enum DiscoveryDealQuality: String, Hashable, Sendable {
    case great
    case nearHistoricalLow
    case average
    case poor

    var title: String {
        switch self {
        case .great: String(localized: "Great price")
        case .nearHistoricalLow: String(localized: "Near historical low")
        case .average: String(localized: "Average price")
        case .poor: String(localized: "Poor deal")
        }
    }

    var symbol: String {
        switch self {
        case .great, .nearHistoricalLow: "checkmark.circle.fill"
        case .average: "minus.circle.fill"
        case .poor: "exclamationmark.triangle.fill"
        }
    }
}

nonisolated enum DiscoveryPriceHistoryRange: String, CaseIterable, Hashable, Sendable {
    case threeMonths = "3M"
    case sixMonths = "6M"
    case year = "1Y"
    case all = "All"

    var since: Date? {
        switch self {
        case .threeMonths: Calendar.current.date(byAdding: .month, value: -3, to: .now)
        case .sixMonths: Calendar.current.date(byAdding: .month, value: -6, to: .now)
        case .year: Calendar.current.date(byAdding: .year, value: -1, to: .now)
        // The service only sends the last three months when no date is given.
        case .all: Date(timeIntervalSince1970: 1_262_304_000)
        }
    }

    var title: String {
        switch self {
        case .threeMonths: String(localized: "3 months")
        case .sixMonths: String(localized: "6 months")
        case .year: String(localized: "1 year")
        case .all: String(localized: "All")
        }
    }
}

nonisolated protocol DiscoveryPricingLoading: Sendable {
    /// Keyed by game. A game missing from the result is not listed.
    func loadOverviews(for games: [AppleGamingWikiGame]) async throws -> [String: DiscoveryPriceSummary]
    func loadOffers(for itadGameID: String) async throws -> [ITADOffer]
    func loadHistory(for itadGameID: String, since: Date?) async throws -> [ITADPriceHistoryPoint]
    func loadReviews(for itadGameID: String) async throws -> [ITADReview]
}

actor ITADPriceService: DiscoveryPricingLoading {
    /// Only read to move the key of older versions into the keychain.
    static let apiKeyDefaultsKey = "itadAPIKey"
    static let countryCodeDefaultsKey = "itadCountryCode"
    static let steamShopID = 61
    private static let baseURL = URL(string: "https://api.isthereanydeal.com")!
    private static let batchSize = 200

    private struct PriceOverviewResponse: Decodable {
        let prices: [PriceOverviewEntry]
    }

    private struct PriceOverviewEntry: Decodable {
        let id: String
        let current: ITADOffer?
        let lowest: ITADHistoricalDeal?
    }

    private struct InfoResponse: Decodable {
        let reviews: [ITADReview]
    }

    private struct PriceListEntry: Decodable {
        let id: String
        let deals: [ITADOffer]
    }

    private let session: URLSession
    private let apiKey: @Sendable () async -> String?
    private let cacheURL: URL?
    private var cache: [String: DiscoveryPriceSummary]?
    private var cacheWriteTask: Task<Void, Never>?

    init(
        applicationSupportURL: URL? = nil,
        session: URLSession = .shared,
        apiKey: @escaping @Sendable () async -> String? = { await MainActor.run { ITADCredentials.shared.effectiveAPIKey } }
    ) {
        self.session = session
        self.apiKey = apiKey
        cacheURL = applicationSupportURL?.appending(path: "Discovery/itad-prices.json", directoryHint: .notDirectory)
    }

    @MainActor static var isConfigured: Bool { ITADCredentials.shared.effectiveAPIKey != nil }

    func loadOverviews(for games: [AppleGamingWikiGame]) async throws -> [String: DiscoveryPriceSummary] {
        if cache == nil { cache = readCache() }
        let country = countryCode
        var result: [String: DiscoveryPriceSummary] = [:]
        var pending: [AppleGamingWikiGame] = []
        for game in games {
            if let cached = cache?["\(country)|\(game.id)"], cached.isFresh() { result[game.id] = cached } else { pending.append(game) }
        }
        for start in stride(from: 0, to: pending.count, by: Self.batchSize) {
            let batch = Array(pending[start..<min(start + Self.batchSize, pending.count)])
            let ids = try await resolveGameIDs(for: batch)
            guard !ids.isEmpty else { continue }
            let response: PriceOverviewResponse = try await post(
                Array(Set(ids.values)), endpoint: "/games/overview/v2?country=\(country)"
            )
            let entries = Dictionary(response.prices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (gameID, id) in ids {
                // A listed game without any price is still a valid answer.
                let summary = DiscoveryPriceSummary(
                    itadGameID: id,
                    bestOffer: entries[id]?.current,
                    historicalLow: entries[id]?.lowest,
                    fetchedAt: .now
                )
                result[gameID] = summary
                cache?["\(country)|\(gameID)"] = summary
            }
            scheduleCacheWrite()
        }
        return result
    }

    func loadOffers(for itadGameID: String) async throws -> [ITADOffer] {
        let response: [PriceListEntry] = try await post(
            [itadGameID],
            endpoint: "/games/prices/v3?country=\(countryCode)"
        )
        return response.first(where: { $0.id == itadGameID })?.deals ?? []
    }

    func loadHistory(for itadGameID: String, since: Date?) async throws -> [ITADPriceHistoryPoint] {
        var query = [
            URLQueryItem(name: "id", value: itadGameID),
            URLQueryItem(name: "country", value: countryCode)
        ]
        if let since { query.append(URLQueryItem(name: "since", value: ISO8601DateFormatter().string(from: since))) }
        return try await get("/games/history/v2", query: query)
    }

    func loadReviews(for itadGameID: String) async throws -> [ITADReview] {
        let response: InfoResponse = try await get("/games/info/v2", query: [URLQueryItem(name: "id", value: itadGameID)])
        return response.reviews
    }

    /// ITAD ids keyed by game. The Steam number is exact; the title is the
    /// fallback for games without one.
    private func resolveGameIDs(for games: [AppleGamingWikiGame]) async throws -> [String: String] {
        var result: [String: String] = [:]
        let steamIDs = Set(games.compactMap(\.steamAppID).map { "app/\($0)" })
        if !steamIDs.isEmpty {
            let mapping: [String: String?] = try await post(steamIDs.sorted(), endpoint: "/lookup/id/shop/\(Self.steamShopID)/v1")
            for game in games {
                if let appID = game.steamAppID, let id = mapping["app/\(appID)"] ?? nil { result[game.id] = id }
            }
        }
        let titles = Set(games.filter { result[$0.id] == nil }.map(\.title))
        if !titles.isEmpty {
            let mapping: [String: String?] = try await post(titles.sorted(), endpoint: "/lookup/id/title/v1")
            for game in games where result[game.id] == nil {
                if let id = mapping[game.title] ?? nil { result[game.id] = id }
            }
        }
        return result
    }

    private func post<Request: Encodable, Response: Decodable>(_ body: Request, endpoint: String) async throws -> Response {
        guard let url = URL(string: endpoint, relativeTo: Self.baseURL) else { throw DiscoveryPriceIssue.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private func get<Response: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> Response {
        guard var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw DiscoveryPriceIssue.unavailable
        }
        components.queryItems = query
        guard let url = components.url else { throw DiscoveryPriceIssue.unavailable }
        return try await send(URLRequest(url: url))
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        guard let key = await apiKey() else { throw DiscoveryPriceIssue.missingKey }
        var request = request
        request.timeoutInterval = 15
        request.setValue(key, forHTTPHeaderField: "ITAD-API-Key")
        guard let (data, response) = try? await session.data(for: request) else { throw DiscoveryPriceIssue.unavailable }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403: throw DiscoveryPriceIssue.invalidKey
        case 429: throw DiscoveryPriceIssue.rateLimited
        default: throw DiscoveryPriceIssue.unavailable
        }
        do {
            return try Self.responseDecoder.decode(Response.self, from: data)
        } catch {
            throw DiscoveryPriceIssue.unavailable
        }
    }

    /// Offers end with a full timestamp in one endpoint and a bare date in
    /// another. One unreadable date would discard the whole answer.
    private static let responseDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported date: \(value)")
        }
        return decoder
    }()

    private static func date(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [
            .withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds], .withFullDate
        ] {
            formatter.formatOptions = options
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    private var countryCode: String {
        let configured = UserDefaults.standard.string(forKey: Self.countryCodeDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let configured, configured.count == 2 { return configured }
        return ExternalContentPreferences.system.systemRegionCode
    }

    private func readCache() -> [String: DiscoveryPriceSummary] {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let stored = (try? decoder.decode([String: DiscoveryPriceSummary].self, from: data)) ?? [:]
        return stored.filter { $0.value.isFresh() }
    }

    private func writeCache() {
        guard let cacheURL, let cache else { return }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(cache).write(to: cacheURL, options: .atomic)
        } catch {
            // Prices remain available for the current session when persistence is unavailable.
        }
    }

    private func scheduleCacheWrite() {
        cacheWriteTask?.cancel()
        cacheWriteTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.writeCache()
        }
    }
}
