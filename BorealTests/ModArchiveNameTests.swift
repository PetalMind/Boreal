import Foundation
import Testing
@testable import Boreal

struct ModArchiveNameTests {
    @Test(arguments: [
        ("SkyUI_5_2_SE-12604-5-2SE-1566230400.7z", "SkyUI_5_2_SE", "5.2SE", 12604),
        ("Better Combat-101-1-0-3-1700000000 (1).zip", "Better Combat", "1.0.3", 101),
        ("Extra-Large Maps-77-1700000000.rar", "Extra-Large Maps", nil, 77)
    ] as [(String, String, String?, Int)])
    func readsNexusNames(file: String, name: String, version: String?, modID: Int) {
        let archive = ModArchiveName(file)
        #expect(archive.name == name)
        #expect(archive.version == version)
        #expect(archive.nexusModID == modID)
    }

    @Test(arguments: ["MyMod.zip", "Mod v1.2", "Patch-2-0.zip", "Map-1234567890.zip"])
    func leavesOtherNamesAlone(file: String) {
        let archive = ModArchiveName(file)
        #expect(archive.version == nil)
        #expect(archive.nexusModID == nil)
        #expect(archive.name == file.replacingOccurrences(of: ".zip", with: ""))
    }

    @Test func newerArchiveUpdatesTheInstalledMod() {
        let mod = installed("SkyUI", modID: 12604)
        let state = state([mod])
        #expect(ModIdentity.existingModID(for: "SkyUI-12604-5-3-1666230400.7z", in: state) == mod.id)
        // The same name from another page is another mod.
        #expect(ModIdentity.existingModID(for: "SkyUI-999-1-0-1666230400.7z", in: state) == nil)
    }

    @Test func recognisesModsAddedByEarlierVersions() {
        let mod = installed("SkyUI-12604-5-2-1566230400", modID: nil)
        #expect(ModIdentity.existingModID(for: "SkyUI-12604-5-3-1666230400.7z", in: state([mod])) == mod.id)
    }

    @Test func linksToTheModPage() {
        let mod = installed("SkyUI", modID: 12604)
        #expect(ModGameAdapter.skyrimSpecialEdition.nexusPage(for: mod)?.absoluteString == "https://www.nexusmods.com/skyrimspecialedition/mods/12604")
        #expect(ModGameAdapter.skyrimSpecialEdition.nexusPage(for: installed("Own", modID: nil)) == nil)
        #expect(ModGameAdapter.gtaSanAndreasDefinitiveEdition.nexusPage(for: mod) == nil)
    }

    private func installed(_ name: String, modID: Int?) -> InstalledMod {
        InstalledMod(name: name, priority: 0, stagingRelativePath: "x", files: [], plugins: [], nexusModID: modID)
    }

    private func state(_ mods: [InstalledMod]) -> ModGameState {
        let gameID = UUID()
        return ModGameState(gameID: gameID, profileID: "default", profileName: "Default", mods: mods, plugins: [], deployment: .empty(gameID: gameID))
    }
}
