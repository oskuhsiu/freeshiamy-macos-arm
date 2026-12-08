# FreeShiamy reference data

These files come from the existing Android and iOS projects. The macOS build copies the dictionaries and the OpenCC attribution into its app bundle. All runtime lookup is local.

| File | Contents and provenance |
| --- | --- |
| [`freeshiamy.cin`](freeshiamy.cin) | 26,288 mapping rows for 21,915 distinct codes. The Android README attributes the table to a community contributor who assembled it manually. The upstream iOS and Android copies are byte-identical. The macOS copy moves `「`, `」`, and `、` to the first position for `[`, `]`, and `'`, respectively. |
| [`cht_spells.cin`](cht_spells.cin) | 26,092 pronunciation rows used for Zhuyin and homophone lookup. The Android README attributes the dataset to Taiwan Ministry of Education public data. The iOS and Android copies are byte-identical. |
| [`opencc/TSCharacters.txt`](opencc/TSCharacters.txt) | OpenCC `ver.1.1.9` character mappings. FreeShiamy uses the first target per character. Phrase-level conversion and regional vocabulary are outside this data’s scope. |
| [`opencc/LICENSE`](opencc/LICENSE), [`opencc/SOURCE`](opencc/SOURCE) | The Apache 2.0 license and source attribution shipped with the Android copy. |

The repositories were fetched using `gh`. The source revisions are Android `d19a2822d4c65f15348839bbe1f1b76364233ad2` and iOS `c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002`. The Android OpenCC attribution pins commit `556ed22496d650bd0b13b6c163be9814637970ae`. [Android data and provenance](https://github.com/oskuhsiu/freeshiamy-android/blob/d19a2822d4c65f15348839bbe1f1b76364233ad2/README.md#資料來源) · [Android assets](https://github.com/oskuhsiu/freeshiamy-android/tree/d19a2822d4c65f15348839bbe1f1b76364233ad2/app/src/main/assets) · [iOS resources](https://github.com/oskuhsiu/freeshiamy-ios/tree/c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002/FreeShiamyKeyboard/Resources) · [OpenCC source dictionary](https://github.com/BYVoid/OpenCC/blob/556ed22496d650bd0b13b6c163be9814637970ae/data/dictionary/TSCharacters.txt)

The Android repository provides attribution for the first two tables without an explicit data license. The files here serve the user’s local build. OpenCC’s license applies to its own files.

From the project root, verify the stored files against [`SHA256SUMS`](SHA256SUMS) with `cd docs/data && shasum -a 256 -c SHA256SUMS`. The [behavior guide](../boshiamy-behavior.md) gives sample rows and sequences to check against these copies.
