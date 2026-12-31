// The word that opens the microphone, in what the dictation of iOS writes.

import XCTest
@testable import T3Voice

final class CallWordTests: XCTestCase {
    private func calls(_ word: String, in written: String) -> Int? {
        CallWord(word)?.ends(in: CallWord.letters(of: written)).count
    }

    func testTheWordIsHeardEachTimeAlsoWhenItIsMisspelled() {
        XCTAssertEqual(calls("Majordome", in: "Dis majordome, où en sont les tests ? Merci Major Dôme"), 2)
        XCTAssertEqual(calls("Majordome", in: "Majordomme lance le déploiement"), 1)
        XCTAssertEqual(calls("Écoute-moi bien", in: "écoutez moi bien"), 1)
    }

    func testOtherWordsAreNotTheCall() {
        XCTAssertEqual(calls("Majordome", in: "Le major dort encore à la maison"), 0)
        XCTAssertEqual(calls("T3", in: "Trois threads tournent"), 0)
    }

    func testWhatFollowsTheWordStartsAfterItsLastLetter() {
        XCTAssertEqual(CallWord("Majordome")?.ends(in: CallWord.letters(of: "Majordome et")), [9])
    }

    func testAnEmptyFieldIsNoWord() {
        XCTAssertNil(CallWord(" "))
    }
}
