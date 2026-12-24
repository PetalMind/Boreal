import Foundation

/// What the file name of a mod archive says about the mod.
///
/// Nexus Mods names every download "Name-modID-version-timestamp", with the
/// dots of the version written as dashes: "SkyUI_5_2_SE-12604-5-2SE-1566230400".
/// Reading that form keeps the name stable between releases, so a newer archive
/// is recognised as an update, and it supplies the version and the mod page.
nonisolated struct ModArchiveName: Equatable, Sendable {
    let name: String
    let version: String?
    let nexusModID: Int?

    private static let archiveExtensions: Set<String> = ["zip", "7z", "rar", "dzip", "dazip", "pak"]

    init(_ fileName: String) {
        let url = URL(fileURLWithPath: fileName)
        let base = Self.archiveExtensions.contains(url.pathExtension.lowercased())
            ? url.deletingPathExtension().lastPathComponent
            : url.lastPathComponent
        // Browsers add " (1)" to a repeated download.
        let pattern = #"^(.+?)-([0-9]{1,9})-(?:(.+)-)?[0-9]{10}(?: ?\([0-9]+\))?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
              let nameRange = Range(match.range(at: 1), in: base),
              let idRange = Range(match.range(at: 2), in: base),
              let modID = Int(base[idRange]), modID > 0 else {
            name = base
            version = nil
            nexusModID = nil
            return
        }
        name = base[nameRange].trimmingCharacters(in: .whitespaces)
        version = Range(match.range(at: 3), in: base).map { base[$0].replacingOccurrences(of: "-", with: ".") }
        nexusModID = modID
    }
}

nonisolated extension ModGameAdapter {
    /// The game's section on Nexus Mods. The Definitive Edition of GTA has none.
    var nexusURL: URL? {
        let path: String? = switch self {
        case .skyrimSpecialEdition: "skyrimspecialedition"
        case .gtaSanAndreas: "gtasanandreas"
        case .gtaSanAndreasDefinitiveEdition: nil
        case .dragonAgeOrigins: "dragonage"
        case .witcher2: "witcher2"
        case .witcher3: "witcher3"
        }
        return path.flatMap { URL(string: "https://www.nexusmods.com/\($0)") }
    }

    func nexusPage(for mod: InstalledMod) -> URL? {
        guard let modID = mod.nexusModID else { return nil }
        return nexusURL?.appending(path: "mods/\(modID)")
    }
}
