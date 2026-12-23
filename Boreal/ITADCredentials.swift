import Foundation
import Observation

/// The IsThereAnyDeal API key. It lives in the keychain; versions up to 1.0.26
/// kept it as plain text in the preferences file.
@MainActor
@Observable
final class ITADCredentials {
    static let shared = ITADCredentials()

    var apiKey: String {
        didSet {
            guard apiKey != oldValue else { return }
            Self.persist(apiKey, item: item, defaults: defaults)
        }
    }

    @ObservationIgnored private let item: KeychainItem
    @ObservationIgnored private let defaults: UserDefaults

    init(
        item: KeychainItem = KeychainItem(service: "com.boreal.itad", account: "apiKey"),
        defaults: UserDefaults = .standard
    ) {
        self.item = item
        self.defaults = defaults
        if let legacy = defaults.string(forKey: ITADPriceService.apiKeyDefaultsKey), !legacy.isEmpty {
            apiKey = legacy
            Self.persist(legacy, item: item, defaults: defaults)
        } else {
            apiKey = (try? item.read()) ?? ""
        }
    }

    /// Without a usable keychain the key stays in the preferences: losing it
    /// on the next launch would be worse.
    private static func persist(_ key: String, item: KeychainItem, defaults: UserDefaults) {
        do {
            if key.isEmpty { try item.remove() } else { try item.store(key) }
            defaults.removeObject(forKey: ITADPriceService.apiKeyDefaultsKey)
        } catch {
            defaults.set(key, forKey: ITADPriceService.apiKeyDefaultsKey)
        }
    }

    var effectiveAPIKey: String? {
        for candidate in [apiKey, ProcessInfo.processInfo.environment["ITAD_API_KEY"] ?? ""] {
            let key = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { return key }
        }
        return nil
    }
}
