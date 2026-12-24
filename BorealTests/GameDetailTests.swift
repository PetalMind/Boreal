import Foundation
import Testing
@testable import Boreal

@MainActor
struct GameDetailTests {
    @Test func shortPeriodsKeepOneBucketPerDay() {
        let days = days(30)

        let week = GameActivityBucket.buckets(from: days, period: .week)
        #expect(week.count == 7)
        #expect(week.allSatisfy { $0.start == $0.end })
        #expect(week.map(\.duration) == days.suffix(7).map(\.duration))
        #expect(GameActivityBucket.buckets(from: days, period: .month).count == 30)
    }

    @Test func longPeriodsGroupWeeksBackwardsFromTheNewestDay() {
        let days = days(364)

        let buckets = GameActivityBucket.buckets(from: days, period: .quarter)

        // 90 days are 12 whole weeks and 6 days, and the short group comes first.
        #expect(buckets.count == 13)
        #expect(buckets.first?.start == days[364 - 90].date)
        #expect(buckets.first?.end == days[364 - 85].date)
        #expect(buckets.last?.start == days[357].date)
        #expect(buckets.last?.end == days[363].date)
        #expect(buckets.reduce(0) { $0 + $1.duration } == days.suffix(90).reduce(0) { $0 + $1.duration })
        #expect(GameActivityBucket.buckets(from: days, period: .year).count == 52)
    }

    @Test func bucketsHandleFewOrNoDays() {
        #expect(GameActivityBucket.buckets(from: [], period: .year).isEmpty)
        #expect(GameActivityBucket.buckets(from: days(3), period: .quarter).count == 1)
        #expect(GameActivityBucket.buckets(from: days(3), period: .month).count == 3)
    }

    @Test func readinessNeedsAnEnvironmentAndItsRequiredComponents() {
        let environment = WindowsEnvironment(name: "Game")
        func readiness(_ status: ApplicationStatus, missing: Bool = false) -> GameReadiness {
            let application = WindowsApplication(
                name: "Game",
                publisher: "",
                executablePath: "/Game/game.exe",
                installerPath: "",
                environmentID: environment.id,
                status: status
            )
            return GameReadiness(application: application, environment: environment, missingRequiredComponents: missing)
        }

        #expect(GameReadiness(application: nil, environment: environment, missingRequiredComponents: false) == .notConfigured)
        #expect(readiness(.ready) == .ready)
        #expect(readiness(.running) == .ready)
        #expect(readiness(.ready, missing: true) == .needsAttention)
        #expect(readiness(.needsAttention) == .needsAttention)
        #expect(readiness(.installing) == .preparing)
        #expect(readiness(.unavailable) == .unavailable)
    }

    private func days(_ count: Int) -> [GameActivityDay] {
        (0..<count).map { index in
            GameActivityDay(date: Date(timeIntervalSince1970: Double(index) * 86_400), duration: Double(index % 5) * 600)
        }
    }
}
