import FolioKit
import Testing

@Suite struct AnnotationPlacementTests {
    @Test func theCardSaysWhenItsPlaceIsNotCertain() {
        #expect(AnnotationPlacement.placed.note == nil)
        #expect(AnnotationPlacement.ambiguous.note == "Fits several places")
        #expect(AnnotationPlacement.missing.note == "Not found in document")
    }

    @Test func aSuggestionNeedsItsOnePlaceToBeAccepted() {
        for kind in [AnnotationKind.replace, .delete, .insert] {
            #expect(AnnotationPlacement.placed.canAccept(kind))
            #expect(!AnnotationPlacement.ambiguous.canAccept(kind))
            #expect(!AnnotationPlacement.missing.canAccept(kind))
        }
    }

    @Test func aCommentCanBeResolvedWhereverItIs() {
        for placement in [AnnotationPlacement.placed, .ambiguous, .missing] {
            #expect(placement.canAccept(.comment))
        }
        // Accepting a highlight edits nothing, so any of its places will do.
        #expect(AnnotationPlacement.ambiguous.canAccept(.highlight))
        #expect(!AnnotationPlacement.missing.canAccept(.highlight))
    }
}
