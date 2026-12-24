import Foundation
import Testing
@testable import Boreal

@Suite(.serialized)
struct ITADPriceServiceTests {
    @Test func loadsPricesForManyGamesWithOneRequest() async throws {
        ITADURLProtocol.reset([
            "/lookup/id/shop/61/v1": #"{"app/10":"id-a","app/20":null}"#,
            "/lookup/id/title/v1": #"{"Second":"id-b","Third":null}"#,
            "/games/overview/v2": """
            {"prices":[
              {"id":"id-a","current":\(offer(expiry: "\"2026-12-31\"", voucher: "\"SAVE10\"")),
               "lowest":{"shop":{"id":61,"name":"Steam"},"price":\(price(5)),"regular":null,"cut":75,"timestamp":"2025-01-01T00:00:00+01:00"}},
              {"id":"id-b","current":null,"lowest":null}
            ],"bundles":[]}
            """
        ])
        let games = [game("First", steamAppID: "10"), game("Second", steamAppID: "20"), game("Third")]

        let result = try await service().loadOverviews(for: games)

        let first = try #require(result[games[0].id])
        #expect(first.itadGameID == "id-a")
        #expect(first.bestOffer?.voucher == "SAVE10")
        #expect(first.bestOffer?.expiry != nil)
        #expect(first.historicalLow?.price.amount == 5)
        #expect(result[games[1].id]?.bestOffer == nil)
        #expect(result[games[1].id] != nil)
        #expect(result[games[2].id] == nil)
        #expect(ITADURLProtocol.requests.filter { $0.path.contains("overview") }.count == 1)
        #expect(ITADURLProtocol.requests.allSatisfy { $0.key == "test-key" })
    }

    @Test func readsHistoryWithWithdrawnGames() async throws {
        ITADURLProtocol.reset(["/games/history/v2": """
        [{"timestamp":"2026-02-01T10:00:00+01:00","shop":{"id":61,"name":"Steam"},"deal":null},
         {"timestamp":"2026-01-01T10:00:00+01:00","shop":{"id":61,"name":"Steam"},"deal":{"price":\(price(20)),"regular":\(price(40)),"cut":50}}]
        """])

        let history = try await service().loadHistory(for: "id-a", since: DiscoveryPriceHistoryRange.all.since)

        #expect(history.count == 2)
        #expect(history[0].deal == nil)
        #expect(history[1].deal?.price.amount == 20)
        // Without a start date the service only sends the last three months.
        #expect(ITADURLProtocol.requests.last?.query.contains("since=2010-01-01") == true)
    }

    @Test(arguments: [(401, DiscoveryPriceIssue.invalidKey), (403, .invalidKey), (429, .rateLimited), (500, .unavailable)])
    func tellsWhyPricesAreMissing(status: Int, issue: DiscoveryPriceIssue) async {
        ITADURLProtocol.reset(["/": "{}"], status: status)
        await #expect(throws: issue) { try await service().loadOffers(for: "id-a") }
    }

    @Test func asksForAKeyBeforeSendingAnything() async {
        ITADURLProtocol.reset([:])
        await #expect(throws: DiscoveryPriceIssue.missingKey) { try await service(key: nil).loadOffers(for: "id-a") }
        #expect(ITADURLProtocol.requests.isEmpty)
    }

    @Test func readsReviews() async throws {
        ITADURLProtocol.reset(["/games/info/v2": #"{"id":"id-a","title":"First","reviews":[{"score":null,"source":"Metascore","count":0,"url":"https://a.example"},{"score":91,"source":"OpenCritic","count":80,"url":"https://b.example"}]}"#])

        let reviews = try await service().loadReviews(for: "id-a")

        #expect(reviews.map(\.score) == [nil, 91])
    }

    private func service(key: String? = "test-key") -> ITADPriceService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ITADURLProtocol.self]
        return ITADPriceService(session: URLSession(configuration: configuration), apiKey: { key })
    }

    private func price(_ amount: Int) -> String { #"{"amount":\#(amount),"amountInt":\#(amount * 100),"currency":"PLN"}"# }

    private func offer(expiry: String, voucher: String) -> String {
        """
        {"shop":{"id":35,"name":"GOG"},"price":\(price(10)),"regular":\(price(20)),"cut":50,"voucher":\(voucher),"storeLow":null,
         "flag":null,"drm":[],"platforms":[{"id":1,"name":"Windows"}],"timestamp":"2026-12-01T10:00:00+01:00","expiry":\(expiry),"url":"https://itad.link/x/"}
        """
    }
}

struct PriceHistoryStepTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func followsTheLowestPriceAcrossShops() {
        let steps = PriceHistoryStep.lowestPrices(in: [
            point(3, shop: 2, amount: nil),
            point(0, shop: 1, amount: 40),
            point(1, shop: 2, amount: 20),
            point(2, shop: 1, amount: 30)
        ], until: start + 10)

        // The higher price of the first shop does not show until the second one stops selling.
        #expect(steps.map(\.price.amount) == [40, 20, 30, 30])
        #expect(steps.map { $0.date.timeIntervalSince(start) } == [0, 1, 3, 10])
        #expect(steps[1].shopName == "Shop 2")
    }

    @Test func ignoresOtherCurrencies() {
        let steps = PriceHistoryStep.lowestPrices(in: [
            point(0, shop: 1, amount: 5, currency: "USD"), point(1, shop: 1, amount: 40)
        ], until: start + 1)
        #expect(steps.map(\.price.amount) == [40])
        #expect(PriceHistoryStep.lowestPrices(in: [point(0, shop: 1, amount: nil)]).isEmpty)
    }

    @Test func recognisesTheLowestPriceEver() {
        #expect(summary(price: 10, cut: 50, low: 10).isAtHistoricalLow)
        #expect(!summary(price: 11, cut: 50, low: 10).isAtHistoricalLow)
        // A game that was never discounted is always at its "lowest" price.
        #expect(!summary(price: 10, cut: 0, low: 10).isAtHistoricalLow)
        #expect(!summary(price: 10, cut: 50, low: 10, currency: "USD").isAtHistoricalLow)
    }

    private func point(_ seconds: TimeInterval, shop: Int, amount: Double?, currency: String = "PLN") -> ITADPriceHistoryPoint {
        ITADPriceHistoryPoint(
            timestamp: start + seconds,
            shop: ITADShop(id: shop, name: "Shop \(shop)"),
            deal: amount.map { .init(price: ITADPrice(amount: $0, amountInt: nil, currency: currency), regular: nil, cut: nil) }
        )
    }

    private func summary(price: Double, cut: Int, low: Double, currency: String = "PLN") -> DiscoveryPriceSummary {
        let shop = ITADShop(id: 1, name: "Shop")
        return DiscoveryPriceSummary(
            itadGameID: "id",
            bestOffer: ITADOffer(
                shop: shop, price: ITADPrice(amount: price, amountInt: nil, currency: "PLN"), regular: nil, cut: cut, storeLow: nil,
                drm: [], platforms: [], timestamp: start, expiry: nil, voucher: nil, url: "https://a.example"
            ),
            historicalLow: ITADHistoricalDeal(
                shop: shop, price: ITADPrice(amount: low, amountInt: nil, currency: currency), regular: nil, cut: nil, timestamp: start
            ),
            fetchedAt: start
        )
    }
}

struct GameRatingTests {
    @Test func manyReviewsOutrankAFewPerfectOnes() throws {
        let small = try #require(StoreRating(positivePercent: 100, reviewCount: 3).sortScore)
        let large = try #require(StoreRating(positivePercent: 95, reviewCount: 30_000).sortScore)
        #expect(large > small)
        #expect(StoreRating().sortScore == nil)
    }

    @Test func listsEverySourceOnce() {
        let scores = GameScore.make(
            rating: StoreRating(positivePercent: 95, reviewCount: 1_000, criticScore: 88),
            provider: .steam,
            steamAppID: "10",
            reviews: [
                ITADReview(score: 94, source: "Steam", count: 900, url: "https://a.example"),
                ITADReview(score: 88, source: "Metascore", count: 40, url: "https://b.example"),
                ITADReview(score: 91, source: "OpenCritic", count: 80, url: "https://c.example"),
                ITADReview(score: nil, source: "User Score", count: nil, url: "https://d.example")
            ]
        )
        #expect(scores.map(\.source) == ["Steam", "Metacritic", "OpenCritic"])
        #expect(scores.map(\.value) == ["95%", "88/100", "91/100"])
        #expect(scores[0].url?.absoluteString.contains("/app/10/") == true)
    }

    @Test func protonScoreIsAShareOfOne() {
        let profile = CommunityCompatibility(source: .protonDB, tier: .gold, score: 0.82, reportCount: 5, fetchedAt: .now)
        #expect(profile.scoreText == "82/100")
    }
}

private func game(_ title: String, steamAppID: String? = nil) -> AppleGamingWikiGame {
    AppleGamingWikiGame(
        title: title, pageURL: "https://wiki.example/\(title)", native: .unknown, rosetta2: .unknown, crossover: .unknown,
        wine: .unknown, parallels: .unknown, linuxARM: .unknown, steamAppID: steamAppID
    )
}

private nonisolated final class ITADURLProtocol: URLProtocol {
    struct Recorded { let path: String; let query: String; let key: String? }
    nonisolated(unsafe) static var responses: [String: String] = [:]
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var requests: [Recorded] = []

    static func reset(_ responses: [String: String], status: Int = 200) {
        self.responses = responses
        self.status = status
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.requests.append(Recorded(path: url.path, query: url.query ?? "", key: request.value(forHTTPHeaderField: "ITAD-API-Key")))
        let body = Self.responses.first { url.path.contains($0.key) }?.value
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}
