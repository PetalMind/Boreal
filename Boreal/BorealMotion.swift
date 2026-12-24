import SwiftUI

/// Shared timing for pointer feedback, state changes and navigation.
/// Controls answer quickly and without bounce. Only artwork, tabs and focus,
/// which move as one object, may overshoot slightly.
enum BorealMotion {
    static let instant = Animation.smooth(duration: 0.12)
    static let hover = Animation.smooth(duration: 0.18)
    static let control = Animation.smooth(duration: 0.22)
    static let stateChange = Animation.smooth(duration: 0.28)
    static let panel = Animation.smooth(duration: 0.32)
    static let navigation = Animation.spring(duration: 0.36, bounce: 0)
    static let hero = Animation.spring(duration: 0.42, bounce: 0)
    /// Ends exactly on time, so the library can take the cover back unnoticed.
    static let pageClosing = Animation.timingCurve(0.3, 0, 0.1, 1, duration: 0.32)
    static let reorder = Animation.spring(duration: 0.38, bounce: 0.08)
    static let scroll = Animation.smooth(duration: 0.28)
    static let inputDuration: TimeInterval = 0.06
    static let input = Animation.linear(duration: inputDuration)
    static let activity = Animation.easeInOut(duration: 1.2)
    static let progress = Animation.smooth(duration: 0.4)
    static let reduced = Animation.easeOut(duration: 0.10)

    /// The selection mark that travels between tabs.
    static let selection = Animation.spring(duration: 0.36, bounce: 0.14)
    /// Covers and console cards rising towards the pointer or focus.
    static let lift = Animation.spring(duration: 0.34, bounce: 0.2)
    /// Follows the pointer across a cover.
    static let pointer = Animation.smooth(duration: 0.2)
    /// Slow zoom of wide artwork behind text.
    static let zoom = Animation.smooth(duration: 0.7)
    /// Content arriving on a page.
    static let entrance = Animation.spring(duration: 0.5, bounce: 0)
    /// Pictures replacing their placeholder.
    static let artwork = Animation.easeOut(duration: 0.3)

    static let entranceStep: TimeInterval = 0.035
}

struct BorealMotionEnvironment {
    let reduceMotion: Bool

    var instant: Animation? { reduceMotion ? nil : BorealMotion.instant }
    var hover: Animation? { reduceMotion ? nil : BorealMotion.hover }
    var control: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.control }
    var stateChange: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.stateChange }
    var panel: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.panel }
    var navigation: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.navigation }
    var hero: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.hero }
    var pageClosing: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.pageClosing }
    var reorder: Animation? { reduceMotion ? nil : BorealMotion.reorder }
    var scroll: Animation? { reduceMotion ? nil : BorealMotion.scroll }
    var input: Animation? { reduceMotion ? nil : BorealMotion.input }
    var progress: Animation? { reduceMotion ? nil : BorealMotion.progress }
    var selection: Animation? { reduceMotion ? nil : BorealMotion.selection }
    var lift: Animation? { reduceMotion ? nil : BorealMotion.lift }
    var pointer: Animation? { reduceMotion ? nil : BorealMotion.pointer }
    var zoom: Animation? { reduceMotion ? nil : BorealMotion.zoom }
    var entrance: Animation? { reduceMotion ? nil : BorealMotion.entrance }
    var artwork: Animation? { reduceMotion ? BorealMotion.reduced : BorealMotion.artwork }

    /// Reduced motion and disabled controls never change their geometry.
    func interactionScale(isHovered: Bool = false, isPressed: Bool = false, isEnabled: Bool = true) -> CGFloat {
        guard !reduceMotion, isEnabled else { return 1 }
        return isPressed ? 0.97 : (isHovered ? 1.025 : 1)
    }

    /// Reveals a step of the game page while its cover flies in. Every step
    /// ends before `hero`, because the rest of the page is built right after.
    /// Leaving is never staggered, so the way back stays quick.
    func reveal(step: Int, isVisible: Bool) -> Animation? {
        guard !reduceMotion else { return BorealMotion.reduced }
        return isVisible
            ? BorealMotion.panel.delay(Double(step) * BorealMotion.entranceStep)
            : BorealMotion.instant
    }
}
