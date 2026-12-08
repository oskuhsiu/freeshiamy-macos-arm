import Foundation
import Testing
@testable import FreeShiAMyCore

struct BoshiamyEngineTests {
    private static let mobileDictionary = Result {
        let data = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/data", isDirectory: true)

        func read(_ path: String) throws -> String {
            try String(contentsOf: data.appendingPathComponent(path), encoding: .utf8)
        }

        return try BoshiamyDictionary(
            table: read("freeshiamy.cin"),
            phonetics: read("cht_spells.cin"),
            simplified: read("opencc/TSCharacters.txt")
        )
    }

    private func makeEngine() throws -> BoshiamyEngine {
        try BoshiamyEngine(dictionary: Self.mobileDictionary.get())
    }

    private func type(_ keys: String, into engine: inout BoshiamyEngine) {
        for key in keys {
            let result = engine.handle(.text(String(key)))
            #expect(result.handled && !result.rejected && result.committed == nil, "Typing \(key) within \(keys)")
        }
    }

    private func type(_ keys: String, into lookup: inout ZhuyinLookup) {
        for key in keys {
            let accepted = lookup.input(String(key))
            #expect(accepted, "Typing \(key) within \(keys)")
        }
    }

    @Test
    func commitsExactCodesAndResetsBetweenWords() throws {
        var engine = try makeEngine()
        type("a", into: &engine)
        #expect(engine.handle(.space).committed == "對")
        #expect(engine.code.isEmpty && engine.candidates.isEmpty)

        type("oek", into: &engine)
        #expect(engine.handle(.space).committed == "嘸")
        type("mhu", into: &engine)
        #expect(engine.handle(.space).committed == "精")
        type("mhu", into: &engine)
        #expect(engine.handle(.text("1")).committed == "睛")

        type("mhu", into: &engine)
        #expect(engine.handle(.right).handled)
        #expect(engine.handle(.space).committed == "睛")
    }

    @Test
    func previewsRequireExplicitSelectionAndEditingPreservesHostKeys() throws {
        var engine = try makeEngine()
        let idleKeys: [InputKey] = [.space, .enter, .backspace, .escape, .text("1")]
        for key in idleKeys {
            let idle = engine.handle(key)
            #expect(!idle.handled && idle.committed == nil)
        }

        type("aad", into: &engine)
        #expect(engine.candidates.first == "鎯")
        #expect(!engine.isKeyboardSelectable(0))
        let space = engine.handle(.space)
        #expect(space.handled && space.rejected && space.committed == nil)
        #expect(engine.code == "aad")
        #expect(engine.handle(.select(0)).committed == "鎯")

        type("aad", into: &engine)
        #expect(engine.handle(.enter).committed == "aad")
        type("aad", into: &engine)
        #expect(engine.handle(.backspace).handled)
        #expect(engine.code == "aa")
        #expect(engine.handle(.escape).handled)
        #expect(engine.code.isEmpty && engine.candidates.isEmpty)
    }

    @Test
    func pagesCandidatesAndGivesExactCodesPrecedenceOverSuffixes() throws {
        var engine = try makeEngine()
        type("yneu", into: &engine)
        #expect(engine.pageCount == 2)
        #expect(engine.pageCandidates.first == "殼")
        #expect(engine.handle(.pageDown).handled)
        #expect(engine.pageCandidates.first == "鷇")
        #expect(engine.handle(.firstPage).handled)
        #expect(engine.page == 0)
        #expect(engine.handle(.pageDown).handled)
        #expect(engine.handle(.text("0")).committed == "鷇")

        type("mhuv", into: &engine)
        #expect(engine.handle(.space).committed == "睛")
        type("ewdv", into: &engine)
        #expect(engine.handle(.space).committed == "雞")
        type(",gr", into: &engine)
        #expect(engine.handle(.space).committed == "γ")
    }

    @Test
    func preservesLiteralBracketCandidatesAlongsideWildcards() throws {
        var engine = try makeEngine()
        type(",", into: &engine)
        #expect(engine.handle(.space).committed == "，")
        type("[", into: &engine)
        #expect(engine.handle(.space).committed == "「")
        type("]", into: &engine)
        #expect(engine.handle(.text("0")).committed == "」")

        type("a[b", into: &engine)
        #expect(engine.candidates.contains("鈞") && engine.candidates.contains("郎"))
        #expect(engine.isKeyboardSelectable(0))
        #expect(engine.handle(.escape).handled)
        type("cd]", into: &engine)
        #expect(engine.candidates.contains("軔") && engine.candidates.contains("蚪"))
    }

    @Test
    func opensHomophonesBeforeCommittingAndPagesWithSpace() throws {
        var engine = try makeEngine()
        type("'mnfo", into: &engine)
        let lookup = engine.handle(.space)
        #expect(lookup.handled && !lookup.rejected && lookup.committed == nil)
        #expect(engine.pageCandidates.prefix(2).elementsEqual(["瞎", "蝦"]))
        #expect(engine.pageCount > 1)
        #expect(engine.handle(.space).committed == nil)
        #expect(engine.page == 1)
        #expect(engine.handle(.firstPage).handled)
        #expect(engine.handle(.text("1")).committed == "蝦")
        #expect(engine.lastCodeHint == "cfa")
    }

    @Test
    func opensZhuyinResultsWithOptionalTone() throws {
        var engine = try makeEngine()
        type("';vu8", into: &engine)
        #expect(engine.candidates.isEmpty)
        #expect(engine.displayCode == "注音：ㄒㄧㄚ")
        let lookup = engine.handle(.space)
        #expect(lookup.handled && !lookup.rejected && lookup.committed == nil)
        #expect(engine.candidates.contains("蝦") && engine.candidates.contains("下"))
        #expect(engine.handle(.escape).handled)

        type("';vu84", into: &engine)
        #expect(engine.displayCode == "注音：ㄒㄧㄚˋ")
        #expect(engine.handle(.space).committed == nil)
        #expect(engine.candidates.first == "下")
        #expect(!engine.candidates.contains("蝦"))
        #expect(engine.handle(.text("0")).committed == "下")

        type("';2k7", into: &engine)
        #expect(engine.displayCode == "注音：˙ㄉㄜ")
    }

    @Test
    func searchesZhuyinByToneAndShowsCodesBeforeInsertion() throws {
        let engine = try makeEngine()
        var lookup = engine.makeZhuyinLookup()
        let toneWithoutSyllable = lookup.selectTone(.first)
        #expect(!toneWithoutSyllable)
        type("vu8", into: &lookup)

        #expect(lookup.syllable == "ㄒㄧㄚ" && lookup.tone == nil)
        #expect(lookup.candidates.prefix(2).map(\.text) == ["瞎", "蝦"])
        let readings = lookup.candidates.filter { $0.text == "暇" }
        #expect(readings.count == 1 && readings.first?.pronunciations == ["ㄒㄧㄚˊ", "ㄒㄧㄚˋ"])

        let selectedFirstTone = lookup.selectTone(.first)
        #expect(selectedFirstTone)
        #expect(lookup.syllable == "ㄒㄧㄚ" && lookup.tone == .first)
        #expect(!lookup.candidates.contains { $0.text == "下" })
        #expect(lookup.backspace() && lookup.tone == nil)
        #expect(lookup.candidates.contains { $0.text == "下" })

        type("6", into: &lookup)
        let mist = try #require(lookup.candidates.first { $0.text == "霞" })
        #expect(mist.pronunciations == ["ㄒㄧㄚˊ"])
        #expect(mist.codes == ["uox", "uofu"])
        type("4", into: &lookup)
        let unencoded = try #require(lookup.candidates.first { $0.text == "㙈" })
        #expect(unencoded.codes.isEmpty)
    }

    @Test
    func leavesCompositionAloneUntilAnExplicitZhuyinSelection() throws {
        var engine = try makeEngine()
        _ = engine.setMode(.simplified)
        type("mhu", into: &engine)
        var lookup = engine.makeZhuyinLookup()

        type("ㄒㄧㄚ", into: &lookup)
        #expect(engine.code == "mhu" && engine.pageCandidates.first == "精")
        let shrimp = try #require(lookup.candidates.first { $0.text == "蝦" })
        #expect(engine.commitZhuyinCandidate(shrimp).committed == "虾")
        #expect(engine.code.isEmpty && engine.lastCodeHint == "cfa")

        lookup = engine.makeZhuyinLookup()
        type("2k7", into: &lookup)
        #expect(lookup.syllable == "˙ㄉㄜ" && lookup.tone == .neutral)
        #expect(lookup.candidates.contains { $0.text == "的" })
    }

    @Test
    func changesOutputModeAndSimplifiesOnlyOnCommit() throws {
        var engine = try makeEngine()
        type(",,ct", into: &engine)
        #expect(engine.handle(.space).committed == nil)
        #expect(engine.mode == .simplified)
        type("cofu", into: &engine)
        #expect(engine.pageCandidates.first == "蝦")
        #expect(engine.handle(.space).committed == "虾")
        #expect(engine.lastCodeHint == nil)
        type(",,t", into: &engine)
        #expect(engine.handle(.space).committed == nil)
        #expect(engine.mode == .traditional)
        type("cofu", into: &engine)
        #expect(engine.handle(.space).committed == "蝦")
    }

    @Test
    func shortestCodeHintCommitsNormallyAndSkipsCodesSharedByDifferentCharacters() throws {
        var engine = try makeEngine()
        _ = engine.handle(.togglePractice)
        _ = engine.handle(.toggleShortestCodeHints)
        #expect(engine.showsShortestCodeHints && !engine.isPracticing)

        type("feba", into: &engine)
        let result = engine.handle(.space)
        #expect(result.committed == "對" && !result.rejected)
        #expect(engine.lastCodeHint == "a")

        type("ador", into: &engine)
        #expect(engine.handle(.space).committed == "創")
        #expect(engine.lastCodeHint == "bpr")

        type("akp", into: &engine)
        #expect(engine.handle(.space).committed == "龍")
        #expect(engine.lastCodeHint == nil)

        type("bpr", into: &engine)
        #expect(engine.handle(.space).committed == "創")
        #expect(engine.lastCodeHint == nil)

        type("aad", into: &engine)
        #expect(engine.handle(.select(0)).committed == "鎯")
        #expect(engine.lastCodeHint == nil)

        _ = engine.handle(.togglePractice)
        #expect(engine.isPracticing && !engine.showsShortestCodeHints)
        type("feba", into: &engine)
        #expect(engine.handle(.space).rejected)
    }

    @Test
    func shortestCodeHintUsesOriginalCharacterForSimplifiedAndZhuyinCommits() throws {
        var engine = try makeEngine()
        _ = engine.handle(.toggleShortestCodeHints)
        _ = engine.setMode(.simplified)

        type("cofu", into: &engine)
        #expect(engine.handle(.space).committed == "虾")
        #expect(engine.lastCodeHint == "cox")

        var lookup = engine.makeZhuyinLookup()
        type("vu8", into: &lookup)
        let shrimp = try #require(lookup.candidates.first { $0.text == "蝦" })
        #expect(engine.commitZhuyinCandidate(shrimp).committed == "虾")
        #expect(engine.lastCodeHint == "cox")
    }

    @Test
    func practicesShortCodesAndSupportsEnglishAndFullWidthPassThrough() throws {
        var engine = try makeEngine()
        type(",,sp", into: &engine)
        #expect(engine.handle(.space).committed == nil && engine.isPracticing)
        type("feba", into: &engine)
        let practice = engine.handle(.space)
        #expect(practice.rejected && practice.committed == nil)
        #expect(engine.lastCodeHint == "a")
        #expect(engine.handle(.escape).handled)
        type("a", into: &engine)
        #expect(engine.handle(.space).committed == "對")

        type("aad", into: &engine)
        #expect(engine.setMode(.english).committed == "aad")
        let english = engine.handle(.text("A"))
        #expect(!english.handled && english.committed == nil)
        #expect(engine.handle(.toggleWidth).handled && engine.isFullWidth)
        #expect(engine.handle(.text("A")).committed == "Ａ")
        #expect(engine.handle(.space).committed == "　")
    }

    @Test
    func englishLiteralsReachTheHostInHalfWidthAndConvertInFullWidth() throws {
        var engine = try makeEngine()
        _ = engine.setMode(.english)

        let literals = [("A", "Ａ"), ("*", "＊"), ("?", "？")]
        for (text, _) in literals {
            let result = engine.handle(.literal(text))
            #expect(!result.handled && result.committed == nil)
        }

        _ = engine.handle(.toggleWidth)
        for (text, fullWidth) in literals {
            let result = engine.handle(.literal(text))
            #expect(result.handled && result.committed == fullWidth)
        }
    }
}
