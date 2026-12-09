# Boshiamy typing behavior on macOS

FreeShiamy uses the code and pronunciation tables from the existing FreeShiamy mobile projects. This document explains the Boshiamy rules people use to work out a code, the keyboard behavior described in the vendor’s X2 manual, and how to check examples against the community tables. The current X2 release supports Apple Silicon. The vendor documents an upgrade path for older Mac and X1 licenses. [X2 for Mac and upgrade FAQ](https://boshiamy.com/product_x2_dl.php)

## Working out a code

Boshiamy (嘸蝦米) assigns roots (字根) to Latin letter keys using shape, sound, or meaning. A letter can represent several different roots. For example, `O` resembles 口, `M` is associated with the sound of 米, and `G` represents 女 through the English word “girl.” 粉 takes 米 (`M`), 八 (`B`), and 刀 (`D`) to make `mbd`. The user works out and types the code. The IME retrieves the corresponding rows from its code table. [Official beginner tutorial](https://boshiamy.com/tutorial_beginner.php) · [Official root chart](https://boshiamy.com/tutorial_beginner.php?page=3)

1. Take roots in ordinary writing order, generally top to bottom, left to right, and outside to inside. Prefer the root with more strokes when several could account for the same strokes. For 李, use 木 before 子. When writing order is unclear, the rules use visible component order. Three components lined up at the same height go left to right, while a higher component goes first when they are uneven. Dots above a root come before it and dots below or inside come after it. Three-sided and four-sided enclosures count as independent roots. For example, `dnm` takes the enclosure as its own root after 日 when decomposing 易.
2. If the decomposition gives one or two roots, append a supplementary root based on the shape made by the last stroke (補短). 月 takes `u` and adds the horizontal-stroke code `e` to give `ue`. 朋 becomes `uue`. When the stroke closes a box, the supplement can be `o`, as in 口 (`oo`) or 合 (`aoo`). The numbers ○ through 十 are the standard one-root exception. Their codes in order are `o e r s f w l c b k j`.
3. If the decomposition gives more than four roots, keep the first three and the last (截長). 靈 becomes `uoow`. Exactly three or four roots need no supplement.
4. The table can also contain tolerated variants, shortened roots, and short codes. For example, `gnn` and `edn` both produce 天. The vendor lists `aur` as the standard code for 俞 and `ai` as an alternative using a shortened root. A character’s shortest table code and its recommended standard decomposition can differ. For example, `feba` and `a` both produce 對.

[Official decomposition rules](https://boshiamy.com/tutorial_beginner.php?page=4) · [Official shortened-root examples](https://boshiamy.com/tutorial_advance.php)

The four-root limit applies to standard character decomposition. The X2 keyboard accepts up to five keys for a code, including custom words and auxiliary candidate suffixes. The supplied FreeShiamy table also has five-key codes. Its keys are `a`–`z` and <code>, . ' [ ]</code>. The vendor’s custom word editor also accepts digits and <code>; / -</code> after an initial root. The existing FreeShiamy root table has no codes using those auxiliary keys. [X2 manual, basic operation and custom entries](https://boshiamy.com/product_x2_dl.php#:~:text=如何用嘸蝦米輸入文字)

## Composition and candidate selection

| Action | X2 behavior and FreeShiamy reference |
| --- | --- |
| Type a root | Update the composition and refresh candidates. Use exact code rows in table order for keyboard selection. Both FreeShiamy mobile apps also show longer matches while composing. In the desktop workflow, longer matches are previews that can be selected by clicking them. |
| `Space` or `0` | Select candidate 0 for an exact code by default. For example, `o e k Space` enters 嘸. If you move the highlight with the arrow keys in FreeShiamy, Space selects the highlighted candidate. With an empty composition, Space and digits go to the focused app. |
| `1`–`9` | Select the corresponding position on the current candidate page. For example, `m h u 1` enters 睛 and `m h u Space` enters 精. |
| `Backspace` | Remove the last root and refresh candidates. An empty composition leaves normal deletion to the focused app. |
| `Esc` | Clear composition or dismiss a lookup. |
| `Page Up` or `Shift+,` | Go to the preceding page. |
| `Page Down` or `Shift+.` | Go to the following page. |
| `Shift+/` | Return to the first page. |
| `Return` | Select the highlighted candidate after moving the highlight with the arrow keys. Press Return directly after typing roots to send them as literal text, such as `a a d Return` to enter `aad`. With an empty composition, Return goes to the focused app. |

Keyboard selection should keep an exact match ahead of prefix previews. For example, `aad` has no exact entry, while `aadb`, `aadk`, and `aado` exist. Space should never silently choose one of those completions. The community table contains repeat rows for `,` and `.`, so candidate construction should remove duplicate output strings while preserving their first occurrence. [X2 manual, composition and paging](https://boshiamy.com/product_x2_dl.php#:~:text=輸入字根及選字) · [FreeShiamy iOS engine](https://github.com/oskuhsiu/freeshiamy-ios/blob/c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002/Shared/FSHShiamyEngine.m) · [FreeShiamy Android keyboard](https://github.com/oskuhsiu/freeshiamy-android/blob/d19a2822d4c65f15348839bbe1f1b76364233ad2/app/src/main/java/me/osku/freeshiamy/FreeShiamyIME.kt)

## Candidate suffixes and punctuation

A suffix gives you a letter-key shortcut to select a secondary candidate. The vendor maps `v r s f w l c b` to candidate numbers `1 2 3 4 5 6 7 8`. A full code from the table has priority. The table already includes `mhuv` for 睛. With `ewd`, candidate 1 is 岰. The exact `ewdv` entry takes priority and gives 雞. A missing extended code can fall back to the suffix rule. In the community table `,g` has `（`, `ㄍ`, `γ`, `ˆ` in that order and `,gr` has no exact entry, so `,gr` can resolve to `γ` through suffix `r`. [Official candidate suffix guide](https://boshiamy.com/tutorial_function.php?page=5&sub=4)

Symbols have table entries of their own. In the supplied table `,` begins with `，`, `.` begins with `。`, `s.` produces `？`, `v.` produces `！`, `vv` produces `、`, `.,` produces `；`, and `..` begins with `：`. `[[` and `]]` start with `『` and `』`. [Official punctuation and symbol examples](https://boshiamy.com/tutorial_beginner.php?page=5)

On macOS, `[ Space` enters `「`, `] Space` enters `」`, and `' Space` enters `、`. The macOS CIN table moves those three rows to the first position for their respective codes. The original mobile table lists `〔` first for both brackets and `’` first for the apostrophe.

## Finding a character when you know only part of its code or its sound

### Wildcards

X2 uses `[` for zero or more unknown roots and `]` for exactly one. `a[b` finds codes that begin with `a` and end in `b`, such as `anb` for 鈞 and `adub` for 郎. `cd]` finds three-key codes beginning with `cd`, such as `cda` for 軔 and `cdj` for 蚪. A whole query must match a code. FreeShiamy checks exact codes first, so the single- and double-bracket punctuation remains available alongside wildcard search. The vendor uses `*` and `?` to explain the meaning of the wildcards. The bracket keys are the documented X2 shortcuts. [X2 manual, wildcard lookup](https://boshiamy.com/product_x2_dl.php#:~:text=萬用字元查詢)

### Homophones

Type an apostrophe followed by the code of a character whose pronunciation you know. With `'mnfo`, choose 瞎 using `Space` or `0` to open a new list of characters with the same reading. In the supplied pronunciation table, 瞎 and 蝦 are the first two `vu8` rows. Choosing 蝦 from the numbered list inserts 蝦. The Mac X2 manual assigns Space to advance pages in this second stage, which FreeShiamy follows on macOS. Android and iOS FreeShiamy use a second Space to commit result zero. A lone apostrophe also has punctuation entries. [X2 manual, homophone lookup](https://boshiamy.com/product_x2_dl.php#:~:text=同音字查詢功能的快速碼) · [FreeShiamy iOS input handling](https://github.com/oskuhsiu/freeshiamy-ios/blob/c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002/FreeShiamyKeyboard/InputViewController.m)

### Zhuyin

Type <code>';</code> to start a pronunciation lookup. On the standard Taiwan Zhuyin keyboard, `v`, `u`, and `8` correspond to ㄒ, ㄧ, and ㄚ. Type `vu8` and press Space to open results, then select the character with its displayed number. Zhuyin digits act as phonetic keys during entry and as selection keys in the results. The mobile table has both tone-specific rows and rows that share a syllable. For example, `vu8` includes 瞎 and 蝦, `vu86` includes 霞, and `vu84` includes 下. This makes it possible to filter by a supplied tone or search across tones when one is omitted. X2 also documents the 倚天 and 許氏 layouts. The mobile references use the standard mapping. [X2 manual, Zhuyin lookup](https://boshiamy.com/product_x2_dl.php#:~:text=注音查詢功能的快速碼) · [FreeShiamy iOS Zhuyin handling](https://github.com/oskuhsiu/freeshiamy-ios/blob/c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002/Shared/FSHZhuyinInput.m)

### Looking up codes from a character

A reverse index can return all known codes for a character. On macOS, select a few characters in the focused app and choose **查詢選取文字的字碼** in the input menu. The mobile engines deduplicate the codes for each value and sort by length, then alphabetically. The first entry is the shortest-code hint. 蝦 has `cfa`, `cox`, and `cofu` in the supplied table. `cofu` is the vendor’s recommended traditional decomposition. The shortest hint from the community data is `cfa`. The table records the codes and their outputs. The vendor’s teaching materials explain the steps of the decomposition. [X2 manual, code lookup and hints](https://boshiamy.com/product_x2_dl.php#:~:text=提示最簡碼) · [FreeShiamy Android Shiamy engine](https://github.com/oskuhsiu/freeshiamy-android/blob/d19a2822d4c65f15348839bbe1f1b76364233ad2/app/src/main/java/me/osku/freeshiamy/engine/ShiamyEngine.kt)

## Input modes

| Mode | X2 behavior | FreeShiamy desktop scope |
| --- | --- | --- |
| Traditional `,,t` | Input with traditional roots and get traditional output. | Use the shared mobile table. |
| Traditional roots with simplified output `,,ct` | Continue typing traditional codes and commit simplified characters. For example, `cofu` gives 虾. | Follow Android by converting at commit with OpenCC’s `TSCharacters.txt`. FreeShiamy uses the first target for each character in the map. Candidate labels and code hints come from the source character. |
| Simplified roots `,,c` | Use a separate mode designed for the shape of simplified characters. | The mobile data includes aliases for some simplified shapes. A complete separate simplified-root table would be needed to reproduce this mode. |
| Japanese `,,j` | Use a separate mode with Japanese kanji shape codes and kana. | Some kana are already in the shared table, such as `a,` for あ and `a.` for ア. These codes work in the same table as the traditional character codes. |
| English and ASCII | X2 documents Caps Lock for direct input, Shift-letter behavior, and Shift-Space to toggle full-width ASCII. | Choose **英文** in the input menu. `Shift+Space` toggles full-width ASCII. In Chinese mode, hold `Shift` to type English letters. Caps Lock off produces lowercase, and Caps Lock on produces uppercase. |
| Shortest-code practice `,,sp` | X2 prompts for the shortest code and requires it before committing. | The practice mode uses the community table’s shortest codes. For example, `feba Space` prompts you to use `a` for 對. |

In FreeShiamy, follow `,,t`, `,,ct`, or `,,sp` with Space or `0`. The X2 manual also documents per-mode custom words, a symbol palette, phonetic layout choices, and optional next-word suggestions. X2 uses preferences and additional tables for these features. [X2 manual, modes and additional features](https://boshiamy.com/product_x2_dl.php#:~:text=多國文字輸入) · [Official language-mode examples](https://boshiamy.com/tutorial_function.php?page=5&sub=7)

## Data sources and verification

The Android project attributes `freeshiamy.cin` to community contributors who assembled it by hand, `cht_spells.cin` to Taiwan Ministry of Education public data, and the traditional-to-simplified map to OpenCC. At the revisions reviewed, iOS and Android have byte-identical root and pronunciation tables. `freeshiamy.cin` contains 26,288 rows across 21,915 distinct codes and 13,542 distinct output strings. `cht_spells.cin` contains 26,092 rows, including separate readings and annotated values. The root table’s row count includes alternate codes and repeated rows. X2 publishes its own coverage figure independently of this table. [FreeShiamy Android data attribution](https://github.com/oskuhsiu/freeshiamy-android/blob/d19a2822d4c65f15348839bbe1f1b76364233ad2/README.md#資料來源) · [Repository revision for the iOS tables](https://github.com/oskuhsiu/freeshiamy-ios/tree/c0bd6f6e09d8dd888d4c2b40f23ba74c96f6d002/FreeShiamyKeyboard/Resources)

Run the following from the macOS project root to inspect the rows bundled with macOS in their stored order. The [data directory](data/README.md) records the upstream revisions and the checksums of the bundled files.

```sh
table=docs/data
rg '^(a|aad[a-z]?|cfa|cofu|cox|edn|ewdv?|feba|gnn|mhuv?|mnfo|oek|yneu)\s' "$table/freeshiamy.cin"
rg "^(,g|,gr|\[\[?|\]\]?|'|,) " "$table/freeshiamy.cin"
rg '^vu8[3467]? ' "$table/cht_spells.cin"
rg '^(嘸|對|蝦)\s' "$table/opencc/TSCharacters.txt"
```

`yneu` supplies twelve table candidates for paging checks. `aad` supplies a prefix-only check. `mhuv`, `ewdv`, and the absence of `,gr` distinguish an existing suffix alias, an exact-code collision, and a computed suffix fallback. `gnn` and `edn` confirm that two alternative codes can produce the same first candidate. To check text insertion, try these sequences in a normal TextEdit document and a browser text area. Confirm that selecting a candidate replaces the marked roots, that canceling clears only the pending roots, and that Backspace, Space, Return, digits, and application shortcuts work normally with an empty composition.
