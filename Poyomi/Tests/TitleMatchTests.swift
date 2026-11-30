import XCTest
@testable import Poyomi

final class TitleMatchTests: XCTestCase {
    func testNormalizeLowercasesAndCollapsesSpaces() {
        XCTAssertEqual(TitleMatch.normalize("  ONE   Piece "), "one piece")
    }

    func testNormalizeFoldsDiacritics() {
        XCTAssertEqual(TitleMatch.normalize("Pokémon Adventures"), "pokemon adventures")
    }

    func testNormalizeDropsBracketedAsides() {
        XCTAssertEqual(TitleMatch.normalize("One Piece (Official)"), "one piece")
        XCTAssertEqual(TitleMatch.normalize("Solo Leveling [Colored] {Fan TL}"), "solo leveling")
    }

    func testNormalizeKeepsTitleThatIsEntirelyBracketed() {
        XCTAssertEqual(TitleMatch.normalize("[Oshi no Ko]"), "oshi no ko")
    }

    func testNormalizeKeepsTextAfterUnclosedBracket() {
        XCTAssertEqual(TitleMatch.normalize("Berserk (Deluxe"), "berserk deluxe")
    }

    func testNormalizeDropsPunctuationAndApostrophes() {
        XCTAssertEqual(TitleMatch.normalize("Frieren: Beyond Journey’s End"), "frieren beyond journeys end")
        XCTAssertEqual(TitleMatch.normalize("Spy×Family!"), "spy family")
        XCTAssertEqual(TitleMatch.normalize("Kaguya-sama: Love Is War"), "kaguya sama love is war")
    }

    func testNormalizeFoldsFullWidthLetters() {
        XCTAssertEqual(TitleMatch.normalize("ＯＮＥ ＰＩＥＣＥ"), "one piece")
    }

    func testScoreIsOneForEqualNormalizedTitles() {
        XCTAssertEqual(TitleMatch.score("One Piece", "ONE PIECE (Official)"), 1)
    }

    func testScoreIsZeroForUnrelatedOrEmptyTitles() {
        XCTAssertEqual(TitleMatch.score("Berserk", "Vagabond"), 0)
        XCTAssertEqual(TitleMatch.score("", "Vagabond"), 0)
        XCTAssertEqual(TitleMatch.score("(Official)", "!!"), 0)
    }

    func testScoreUsesWordJaccardBelowOne() {
        // {one, piece} vs {one, piece, film, red}: 2 / 4, plus the prefix bonus.
        XCTAssertEqual(TitleMatch.score("One Piece", "One Piece: Film Red"), 0.5 + TitleMatch.prefixBonus, accuracy: 0.0001)
        // Same words, different order: high, but never an exact match.
        XCTAssertEqual(TitleMatch.score("Piece One", "One Piece"), 0.99, accuracy: 0.0001)
    }

    func testScorePrefixBonusNeedsWholeWords() {
        let prefixed = TitleMatch.score("One Piece", "One Piece Film Red")
        let reordered = TitleMatch.score("One Piece", "Film Red One Piece")
        XCTAssertGreaterThan(prefixed, reordered)
        XCTAssertEqual(TitleMatch.score("One", "Onepunch Man"), 0)
    }

    func testScoreIsSymmetricAndInRange() {
        let pairs = [("Tower of God", "Tower of God Season 2"), ("Naruto", "Boruto"), ("Blue Lock", "blue lock")]
        for (a, b) in pairs {
            let forward = TitleMatch.score(a, b)
            XCTAssertEqual(forward, TitleMatch.score(b, a), accuracy: 0.0001)
            XCTAssertTrue((0.0...1.0).contains(forward))
        }
    }

    func testExactMatchesMoveFirstKeepingOrder() {
        let titles = ["One Piece Party", "Vagabond", "ONE PIECE", "One Piece (Official)", "One Piece Film"]
        let sorted = TitleMatch.exactMatchesFirst(titles, query: "one piece", title: { $0 })
        XCTAssertEqual(sorted, ["ONE PIECE", "One Piece (Official)", "One Piece Party", "Vagabond", "One Piece Film"])
    }

    func testExactMatchesFirstLeavesOrderAloneWithoutMatchOrQuery() {
        let titles = ["B", "A", "C"]
        XCTAssertEqual(TitleMatch.exactMatchesFirst(titles, query: "D", title: { $0 }), titles)
        XCTAssertEqual(TitleMatch.exactMatchesFirst(titles, query: "  ", title: { $0 }), titles)
    }
}
