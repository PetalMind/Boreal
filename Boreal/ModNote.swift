import Foundation

/// Requirements and warnings that are stored with a mod.
///
/// Profiles keep the English text, so mods installed earlier stay readable and
/// follow the language of the app. `localized` translates it for display.
nonisolated enum ModNote: String, CaseIterable {
    case manualInstaller = "Manual installer detected. Automatic installation is unavailable for this archive."
    case gtaRootFiles = "Files will be deployed next to gta_sa.exe and protected with a Boreal backup."
    case cleoReduxDelegate = "CLEO Redux + CLEO Library (delegate mode)"
    case definitiveCleo = "CLEO Redux JavaScript files will be installed into Gameface/Binaries/Win64/CLEO."
    case definitiveMovies = "The supported intro movies will be installed directly into Gameface/Content/Movies/1080 and backed up by Boreal."
    case definitivePaks = "Unreal Engine .pak files will be installed into Gameface/Content/Paks/~mods."
    case asiLoaderAsVersion = "Ultimate ASI Loader x64 as version.dll"
    case dragonAgeManifest = "Dragon Age: Origins add-in manifest"
    case dragonAgeAddIns = "Boreal will register Manifest.xml in Settings/AddIns.xml during deployment."
    case dragonAgeLoadPaths = "DAZIP and override files use separate Dragon Age load paths."
    case dragonAgeInstaller = "An executable or installer was found. This archive must be installed manually according to its author’s instructions."
    case dragonAgeOnlyDocuments = "The archive contains documentation but no recognizable Dragon Age resource files."
    case dragonAgeFlatOverride = "A flat override package was detected. Documentation files are ignored and the remaining files will be deployed to the DAO override directory."
    case dragonAgeOverrideFolder = "Files will be deployed into Documents/BioWare/Dragon Age/packages/core/override."
    case dragonAgeIsolated = "Boreal keeps each override package isolated and restores overwritten files on profile changes."
    case witcher2Dzip = "The DZIP will be copied unchanged into CookedPC; Boreal does not unpack or merge native Witcher 2 archives."
    case witcher2CookedPC = "Files will be deployed into CookedPC and original files will be backed up before replacement."
    case witcher2Wrapper = "The archive has a single wrapper folder; its contents will be overlaid relative to CookedPC."
    case witcher2NoWrapper = "The archive has no CookedPC wrapper; its files will be overlaid relative to CookedPC."
    case witcher3Backup = "Boreal will stage this archive first and keep a backup of every game file it replaces."
    case witcher3Scripts = "Conflicting Witcher 3 scripts need a Script Merger review; Boreal reports conflicts but does not merge script code."
    case witcher3GameFiles = "This archive includes game-root or user-data files. Review the mod author’s installation instructions before deploying it."
    case witcher3UserData = "User-data files will be deployed inside the linked Wine prefix’s Documents/The Witcher 3 folder."
    case witcher2EnhancedEdition = "The Witcher 2 Enhanced Edition with User Content support"
    case witcher2UserContentPackage = "Files will be kept as a separate UserContent package and mounted in Config/UserContent.ini."
    case witcher2Adventures = "REDkit adventures are selected in the game's New Game → User Content menu after deployment."
    case witcher2UserContent = "The Witcher 2 User Content"
    case witcher3ScriptMerger = "The Witcher 3 script or bundle conflicts may need Script Merger."
    case externalFiles = "Detected in the installed game files. Boreal does not own or deploy these files."

    var message: LocalizedStringResource {
        switch self {
        case .manualInstaller: .Mods.noteManualInstaller
        case .gtaRootFiles: .Mods.noteGtaRootFiles
        case .cleoReduxDelegate: .Mods.noteCleoReduxDelegate
        case .definitiveCleo: .Mods.noteDefinitiveCleo
        case .definitiveMovies: .Mods.noteDefinitiveMovies
        case .definitivePaks: .Mods.noteDefinitivePaks
        case .asiLoaderAsVersion: .Mods.noteAsiLoaderAsVersion
        case .dragonAgeManifest: .Mods.noteDragonAgeManifest
        case .dragonAgeAddIns: .Mods.noteDragonAgeAddIns
        case .dragonAgeLoadPaths: .Mods.noteDragonAgeLoadPaths
        case .dragonAgeInstaller: .Mods.noteDragonAgeInstaller
        case .dragonAgeOnlyDocuments: .Mods.noteDragonAgeOnlyDocuments
        case .dragonAgeFlatOverride: .Mods.noteDragonAgeFlatOverride
        case .dragonAgeOverrideFolder: .Mods.noteDragonAgeOverrideFolder
        case .dragonAgeIsolated: .Mods.noteDragonAgeIsolated
        case .witcher2Dzip: .Mods.noteWitcher2Dzip
        case .witcher2CookedPC: .Mods.noteWitcher2CookedPC
        case .witcher2Wrapper: .Mods.noteWitcher2Wrapper
        case .witcher2NoWrapper: .Mods.noteWitcher2NoWrapper
        case .witcher3Backup: .Mods.noteWitcher3Backup
        case .witcher3Scripts: .Mods.noteWitcher3Scripts
        case .witcher3GameFiles: .Mods.noteWitcher3GameFiles
        case .witcher3UserData: .Mods.noteWitcher3UserData
        case .witcher2EnhancedEdition: .Mods.noteWitcher2EnhancedEdition
        case .witcher2UserContentPackage: .Mods.noteWitcher2UserContentPackage
        case .witcher2Adventures: .Mods.noteWitcher2Adventures
        case .witcher2UserContent: .Mods.noteWitcher2UserContent
        case .witcher3ScriptMerger: .Mods.noteWitcher3ScriptMerger
        case .externalFiles: .Mods.noteExternalFiles
        }
    }

    private static let unrelatedFilesSuffix = " unrelated file(s) will not be installed."

    static func unrelatedFiles(_ count: Int) -> String { "\(count)\(unrelatedFilesSuffix)" }

    /// The names of components and texts of other origin are returned unchanged.
    static func localized(_ text: String) -> String {
        if let note = ModNote(rawValue: text) { return String(localized: note.message) }
        if text.hasSuffix(unrelatedFilesSuffix), let count = Int(text.dropLast(unrelatedFilesSuffix.count)) {
            return String(localized: .Mods.noteUnrelatedFiles(count))
        }
        return text
    }
}
