import SwiftUI
import UniformTypeIdentifiers

extension ModLibraryFilter {
    var title: LocalizedStringResource {
        switch self {
        case .all: .Mods.filterAll
        case .enabled: .Mods.filterEnabled
        case .disabled: .Mods.filterDisabled
        case .conflicts: .Mods.filterConflicts
        }
    }
}

extension ModLibrarySort {
    var title: LocalizedStringResource {
        switch self {
        case .priority: .Mods.sortPriority
        case .name: .Mods.sortName
        case .recentlyInstalled: .Mods.sortRecent
        }
    }
}

extension ModContentType {
    /// Names of tools and formats stay as their authors write them.
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .asiPlugin: .Mods.typeASI
        case .cleo: .Mods.typeCLEO
        case .coreComponent: .Mods.typeCore
        case .rootOverlay: .Mods.typeRoot
        case .config: .Mods.typeConfig
        case .witcher2CookedPC, .witcher3GameFiles: .Mods.typeGameFiles
        case .witcher2UserContent: .Mods.typeUserContent
        case .witcher3Mod: .Mods.typeModFolder
        case .witcher3DLC: .Mods.typeDLCFolder
        case .skyrimData: .Mods.typeData
        case .manual: .Mods.typeManual
        case .unknown: .Mods.typeUnknown
        case .modLoader, .unrealPak, .dragonAgeOverride, .dragonAgeDazip, .skyrimScriptExtender:
            LocalizedStringResource(stringLiteral: displayName)
        }
    }

    var symbol: String {
        switch self {
        case .modLoader, .witcher3Mod: "shippingbox"
        case .asiPlugin: "puzzlepiece.extension"
        case .cleo: "curlybraces.square"
        case .coreComponent: "gearshape.2"
        case .rootOverlay, .witcher2CookedPC: "folder"
        case .unrealPak: "shippingbox.fill"
        case .config: "slider.horizontal.3"
        case .dragonAgeOverride: "folder.badge.gearshape"
        case .dragonAgeDazip: "archivebox"
        case .witcher2UserContent: "person.crop.folder"
        case .witcher3DLC: "folder.badge.plus"
        case .witcher3GameFiles: "doc.badge.gearshape"
        case .skyrimData: "square.stack.3d.up"
        case .skyrimScriptExtender: "bolt.horizontal.circle"
        case .manual: "hand.raised"
        case .unknown: "questionmark.square"
        }
    }
}

extension ModInstallationSource {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .boreal: .Mods.sourceBoreal
        case .external: .Mods.sourceExternal
        }
    }
}

extension ModDeployStrategy {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .rootOverlay, .witcher3GameRoot: .Mods.placeGameFolder
        case .scripts: .Mods.placeScripts
        case .manual: .Mods.placeManual
        case .skyrimDataFolder: .Mods.placeSkyrimData
        case .skyrimScriptExtender: .Mods.placeSkyrimBoth
        case .modLoader, .cleo, .unrealPaks, .dragonAgeOverride, .dragonAgeDazip, .witcher2CookedPC, .witcher2UserContent:
            LocalizedStringResource(stringLiteral: displayName)
        }
    }
}

extension ModRuntimeCompatibility {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .ready: .Mods.runtimeReady
        case .missingComponents: .Mods.runtimeMissing
        case .unknownExecutableVersion: .Mods.runtimeUnverified
        case .unsupportedExecutable: .Mods.runtimeUnsupported
        }
    }
}

extension ModRuntimeState {
    /// Mods cannot load at all, unlike with a version that is only unconfirmed.
    var lacksComponents: Bool { compatibility == .missingComponents || compatibility == .unsupportedExecutable }
}

extension BethesdaPluginClassification {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .plugin: .Mods.pluginRegular
        case .master: .Mods.pluginMaster
        case .light: .Mods.pluginLight
        }
    }
}

extension FomodPluginType {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .required: .Mods.optionRequired
        case .recommended: .Mods.optionRecommended
        case .optional: .Mods.optionOptional
        case .couldBeUsable: .Mods.optionUncertain
        case .notUsable: .Mods.optionUnavailable
        }
    }
}

extension ModGameAdapter {
    /// The Witcher 3 reads its list from the top; elsewhere the last copy of a file stays.
    var firstModWins: Bool { self == .witcher3 }

    var acceptedFormats: String {
        switch self {
        case .skyrimSpecialEdition, .gtaSanAndreas, .witcher3: "ZIP, 7z, RAR"
        case .gtaSanAndreasDefinitiveEdition: "PAK, ZIP, 7z, RAR"
        case .dragonAgeOrigins: "DAZIP, ZIP, 7z, RAR"
        case .witcher2: "DZIP, ZIP, 7z, RAR"
        }
    }

    var importedContentTypes: [UTType] {
        var extensions = ["zip", "7z", "rar"]
        switch self {
        case .gtaSanAndreasDefinitiveEdition: extensions.append("pak")
        case .dragonAgeOrigins: extensions.append("dazip")
        case .witcher2: extensions.append("dzip")
        case .skyrimSpecialEdition, .gtaSanAndreas, .witcher3: break
        }
        return [.archive] + extensions.compactMap { UTType(filenameExtension: $0) }
    }
}

extension ModDeploymentStatus {
    var title: LocalizedStringResource {
        switch self {
        case .checking: .Mods.deploymentChecking
        case .problem: .Mods.deploymentProblem
        case .pending: .Mods.deploymentPending
        case .empty: .Mods.deploymentEmpty
        case .current: .Mods.deploymentCurrent
        }
    }

    var symbol: String {
        switch self {
        case .checking: "arrow.triangle.2.circlepath"
        case .problem: "exclamationmark.triangle.fill"
        case .pending: "circle.dotted"
        case .empty: "circle.dashed"
        case .current: "checkmark.circle.fill"
        }
    }

    var tone: BorealStatusTone {
        switch self {
        case .checking, .empty: .neutral
        case .problem, .pending: .attention
        case .current: .positive
        }
    }
}
