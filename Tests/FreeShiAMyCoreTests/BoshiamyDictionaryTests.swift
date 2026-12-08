import Testing
@testable import FreeShiAMyCore

struct BoshiamyDictionaryTests {
    @Test
    func testStandardCINPreservesCandidateOrderAndKeepsMetadataOut() throws {
        let dictionary = try BoshiamyDictionary(table: """
        \u{FEFF}%gen_inp
        %ename Example
        %keyname begin
        a Ａ
        %keyname end
        %chardef begin
        # table comment
        abc 長字碼
        A 首選
        ab 同字
        a 同字
        a 首選
        az 有 空 格
        aa 𠀀
        #a ＃
        %chardef end
        foo ignored
        """)

        #expect(dictionary.exact("a") == ["首選", "同字"])
        #expect(dictionary.prefix("A") == ["首選", "同字", "長字碼", "有 空 格", "𠀀"])
        #expect(dictionary.exact("az") == ["有 空 格"])
        #expect(dictionary.exact("#a") == ["＃"])
        #expect(dictionary.exact("foo").isEmpty)
        #expect(dictionary.codes(for: "同字") == ["a", "ab"])
        #expect(dictionary.codes(for: "𠀀") == ["aa"])
        #expect(dictionary.maxCodeLength == 3)
        #expect(dictionary.inputKeys == Set("#abcz"))
    }

    @Test
    func testDesktopWildcardsKeepTableCodeOrder() throws {
        let dictionary = try BoshiamyDictionary(table: """
        abcz 補
        b 八
        a 啊
        ab 阿
        axb 甲
        ac 次
        ab 乙
        zz 末
        """)

        #expect(dictionary.wildcard("A[B") == ["阿", "乙", "甲"])
        #expect(dictionary.wildcard("a*b") == ["阿", "乙", "甲"])
        #expect(dictionary.wildcard("a]b") == ["甲"])
        #expect(dictionary.wildcard("a?b") == ["甲"])
        #expect(dictionary.wildcard("a[") == ["補", "啊", "阿", "乙", "甲", "次"])
        #expect(dictionary.wildcard("[b[") == ["補", "八", "阿", "乙", "甲"])
        #expect(dictionary.wildcard("]") == ["八", "啊"])
        #expect(dictionary.wildcard("a]]]]b").isEmpty)
    }

    @Test
    func testPhoneticsAndSimplifiedConversion() throws {
        let dictionary = try BoshiamyDictionary(
            table: "a 妳\nb 你\nc 𠀀\nd 臺灣",
            phonetics: """
            su3 你
            su6 尼
            su3 妳
            su3 妳
            su3 𠀀 # comment
            su3 多字
            su06 娘
            su4 逆
            2k 的
            2k7 地
            """,
            simplified: "臺\t台 檯\n灣\t湾\n𠀀\t𠀁\n"
        )

        #expect(dictionary.homophones(of: "妳") == ["妳", "你", "𠀀"])
        #expect(dictionary.homophones(of: "臺灣") == ["臺灣"])
        #expect(dictionary.values(forPronunciation: "SU3", matchTone: true) == ["你", "妳", "𠀀"])
        #expect(dictionary.values(forPronunciation: "su3", matchTone: false) == ["你", "尼", "妳", "𠀀", "逆"])
        #expect(dictionary.values(forPronunciation: "2k", matchTone: true) == ["的"])
        #expect(dictionary.values(forPronunciation: "2k7", matchTone: true) == ["地"])
        #expect(dictionary.simplified("臺灣𠀀👩🏽‍💻") == "台湾𠀁👩🏽‍💻")
    }

    @Test
    func testEmptyCINReportsLoadError() {
        #expect(throws: BoshiamyDictionary.LoadError.emptyTable) {
            try BoshiamyDictionary(table: "%chardef begin\n%chardef end")
        }
    }
}
