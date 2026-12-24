import Foundation
import Testing
@testable import Boreal

@MainActor
struct GamePagePresentationTests {
    @Test func coverFliesFromTheLibraryAndBack() {
        let id = UUID()
        let page = GamePagePresentation(gameID: id, sourceFrame: CGRect(x: 400, y: 300, width: 200, height: 300))
        page.updatePaneSize(CGSize(width: 900, height: 700))
        page.updateCoverFrame(CGRect(x: 40, y: 100, width: 100, height: 150))
        #expect(page.flight == .init(scale: 2, offset: CGSize(width: 360, height: 200)))
        #expect(page.carriesCover)
        page.open(with: BorealMotionEnvironment(reduceMotion: false))
        #expect(page.isOpen)
        // The header scrolled away, so the library keeps its own cover.
        page.updateCoverFrame(CGRect(x: 40, y: -900, width: 100, height: 150))
        page.close(with: BorealMotionEnvironment(reduceMotion: false)) {}
        #expect(!page.isOpen)
        #expect(page.flight == nil)
        #expect(!page.carriesCover)
    }
}
