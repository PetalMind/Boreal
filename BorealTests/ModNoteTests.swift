import Foundation
import Testing
@testable import Boreal

struct ModNoteTests {
    @Test func notesInExistingProfilesAreTranslated() {
        // Every message has its own text, so none points at the wrong key.
        #expect(Set(ModNote.allCases.map { $0.message.key }).count == ModNote.allCases.count)
        for note in ModNote.allCases {
            #expect(ModNote.localized(note.rawValue) == String(localized: note.message))
        }
    }

    @Test func storedCountIsReadBack() {
        #expect(ModNote.unrelatedFiles(3) == "3 unrelated file(s) will not be installed.")
        #expect(ModNote.localized(ModNote.unrelatedFiles(3)) == String(localized: .Mods.noteUnrelatedFiles(3)))
    }

    @Test(arguments: ["ASI Loader", "IniFiles64.cleo", "", "many unrelated file(s) will not be installed."])
    func otherTextsStayUnchanged(text: String) {
        #expect(ModNote.localized(text) == text)
    }
}
