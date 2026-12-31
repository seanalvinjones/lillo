import Testing
import Foundation
@testable import LilloOverlay

struct OverlayContractTests {
    @Test @MainActor func roundedHoverEntryExitAndLowerIdleCenter() {
        #expect(lilloTestPillHoverAndPlacement())
    }
    @Test func ribbonIsAbsentOutsideLiveTextIncludingImmediateRestart() {
        for phase in ["processing", "polishing", "pasting", "pasted", "idle"] {
            #expect(!lilloRibbonVisible(phase: phase, hasWords: true))
        }
        #expect(!lilloRibbonVisible(phase: "recording", hasWords: false))
        #expect(lilloRibbonVisible(phase: "recording", hasWords: true))
    }

    @Test @MainActor func activeOverlayRecoversIfWindowIsHidden() {
        #expect(lilloTestActiveVisibilityRecovery())
    }
    @Test @MainActor func activeOverlayFollowsTheFocusedFullscreenDisplay() {
        #expect(lilloTestOverlayFollowsActiveScreen())
    }
    @Test @MainActor func activeWordRemainsBeyondTheLineGradient() {
        #expect(lilloRibbonActiveWordStart([]) == 0)
        #expect(lilloRibbonActiveWordStart(["hello"]) == 0)
        let shortPrefix = lilloRibbonActiveWordStart(["a", "longer"])
        let longPrefix = lilloRibbonActiveWordStart(["longer", "a"])
        #expect(shortPrefix > 0 && shortPrefix < 0.5)
        #expect(longPrefix > 0.5 && longPrefix < 1)
        #expect(lilloRibbonActiveWordStart(["hello", "world"]) < 1)
    }
    @Test @MainActor func floatingLilHasNamedAccessibleActionsWithoutTakingFocus() {
        #expect(lilloTestOverlayAccessibleActions())
    }

    @Test @MainActor func hiddenPreferenceDoesNotShowOrCancelRecordingState() {
        #expect(lilloTestHiddenPositionDoesNotPresentOrCancel())
    }
    @Test func topAndBottomRespectSecondaryScreenOrigins() {
        for frame in [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: 300, width: 1920, height: 1080)] {
            let size = CGSize(width: 390, height: 187)
            let bottom = LilloOverlayPosition.bottom.origin(in: frame, panelSize: size)
            let top = LilloOverlayPosition.top.origin(in: frame, panelSize: size)
            #expect(bottom.x == frame.midX - 195 && top.x == bottom.x)
            #expect(bottom.y == frame.minY + 22)
            #expect(top.y + size.height == frame.maxY - 8)
        }
    }

    @Test @MainActor func dragFollowsEventCoordinatesWithoutFeedbackOrShowingWindow() {
        #expect(lilloTestEventDrivenDrag())
    }
    @Test @MainActor func longRibbonKeepsOnlyThreeLinesAndStableAdvancingIDs() {
        let short = lilloTestBoundedRibbon((0..<100).map { "word\($0)" })
        let long = lilloTestBoundedRibbon((0..<2000).map { "word\($0)" })
        #expect(short.lines == 3 && long.lines == 3)
        #expect(long.retained < 40)
        #expect(long.last == "word1999")
        #expect(long.lineID > short.lineID)
        #expect(!lilloNativeOverlayIsVisible())
    }

    @Test func rollingPreviewAddsOnlyNewWordsAndRevisionsReplace() {
        #expect(ribbonTranscriptAddition(previous: ["one", "two", "three"], next: ["two", "three", "four"]) == ["four"])
        #expect(ribbonTranscriptAddition(previous: ["one", "two"], next: ["one", "two", "three"]) == ["three"])
        #expect(ribbonTranscriptAddition(previous: ["one", "two"], next: ["one", "two"]) == [])
        #expect(ribbonTranscriptAddition(previous: ["hello", "their"], next: ["hello", "there"]) == nil)
    }

    @Test @MainActor func approvedLayoutAndHiddenWindowPolicies() {
        #expect(!lilloNativeOverlayIsVisible())
        #expect(lilloTestAlwaysOnTopPolicy())
        #expect(lilloTestImmediateCancel())
        let listening = lilloTestPillWidth(phase: "recording", styleWidth: 85)
        #expect((148...152).contains(listening))
        #expect(lilloTestWaveBarCount() == 9)
        #expect(lilloTestProcessingDotCount() == 3)
        #expect(lilloTestHoverNetContentShift() == 0)
        #expect(lilloTestRibbonUsesFeatherMask())
        #expect(lilloTestRibbonUsesSeparateBackdropFeather())
        #expect(lilloTestRibbonBackdropBlurOpacity() >= 0.9)
        #expect(lilloRibbonBackdropHeight(lineCount: 1) == 69)
        #expect(lilloRibbonBackdropHeight(lineCount: 2) == 92)
        #expect(lilloRibbonBackdropHeight(lineCount: 50) == 92)
        #expect(!lilloNativeOverlayIsVisible())
    }
}
