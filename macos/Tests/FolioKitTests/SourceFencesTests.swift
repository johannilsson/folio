import Testing

@testable import FolioKit

@Suite struct SourceFencesTests {
    func parts(_ lines: [String]) -> [SourceFences.Part] {
        var fences = SourceFences()
        return lines.map { fences.read($0) }
    }

    @Test func aBlockIsReadFromItsFenceToTheOneThatClosesIt() {
        let found = parts(["a", "```Swift", "b", "```  ", "c"])
        #expect(found == [.text, .opening(language: "swift"), .code, .closing, .text])
    }

    @Test func aFenceWithTextAfterItDoesNotCloseABlock() {
        let found = parts(["```", "one", "```js", "two", "```", "a"])
        #expect(found == [.opening(language: ""), .code, .code, .code, .closing, .text])
    }

    @Test func aShorterFenceOrOneOfTheOtherCharacterDoesNotCloseABlock() {
        let long = parts(["````md", "```", "~~~~", "`````", "a"])
        #expect(long == [.opening(language: "md"), .code, .code, .closing, .text])
        let tildes = parts(["~~~", "```", "~~~", "a"])
        #expect(tildes == [.opening(language: ""), .code, .closing, .text])
    }

    @Test func aFenceMayBeIndentedByATab() {
        let found = parts(["\t```", "\ta", "\t```", "b"])
        #expect(found == [.opening(language: ""), .code, .closing, .text])
    }
}
