# FreeShiamy for Apple Silicon

Build a native macOS input source for offline Boshiamy typing using the existing FreeShiamy mobile tables. It should install per user, appear in the macOS input menu, and commit Chinese text through the focused app’s text input client. Use its own bundle identifier so it can coexist with the existing Intel input method.

The plan was recorded after a draft of the engine, macOS adapter, and build scripts had been started. Treat draft behavior as provisional until the verification steps below pass.

## References and data

- [Boshiamy behavior and compatibility](../docs/boshiamy-behavior.md) documents decomposition, shortcuts, selection, lookups, and the differences between the mobile apps and the vendor’s Mac X2 manual.
- [macOS implementation research](../docs/macos-input-method.md) records InputMethodKit callbacks, app bundle metadata, registration, and text client compatibility.
- [Reference data](../docs/data/README.md) records the original files, pinned Android and iOS revisions, provenance, and SHA-256 hashes. The build copies these files into the app bundle.

## Implementation sequence

1. **Pin the mobile inputs.** Fetch both repositories with `gh`. Compare the root-code and Zhuyin tables byte for byte, keep the Android OpenCC data and attribution, and record the hashes. Use the iOS Foundation engine and Android tests as behavioral references for a Swift port. Keep the order of matching rows and remove repeated outputs without reordering candidates.
2. **Finish the composition engine.** Separate exact matches from longer mobile-style previews. Support Space and `0`–`9` selection, arrows and page keys, Esc, Backspace, literal Return, punctuation, and suffixes `v/r/s/f/w/l/c/b` with exact-code precedence. Support bracket wildcards and the two-stage homophone and standard Zhuyin lookups. Keep original table values through lookup, then apply OpenCC conversion at commit in simplified-output mode. Include English, width switching, shortest-code hints, and practice mode. Keep all lookup and composition state local.
3. **Connect the engine to macOS.** Create an `IMKServer`, one session controller per text client, and a nonactivating AppKit candidate panel placed at the caret. Keep marked text and committed text synchronized. Expose modes and selected-text code lookup from the input-source menu. Preserve the host’s Command, Control, and Option shortcuts, dead keys, and ordinary Space, Return, and Delete when idle. Follow macOS’s current input-source switching settings.
4. **Package the app.** Build an arm64 `.app` with the correct input-method metadata and a local code signature. Install it in `~/Library/Input Methods`, register and enable it through Text Input Source Services, and verify it is selectable. Leave the user’s currently selected source in place unless selecting FreeShiamy is requested or needed for an interactive smoke test. Restore the original selection afterward.
5. **Verify before calling the app usable.** Run the table and engine checks, inspect the signed bundle and its architecture, and exercise real composition with the registered input source. Record the macOS version, host apps tested, and any checks still outstanding. Write the build and install instructions once the corresponding commands are verified.

## Acceptance checks

| Area | Check |
| --- | --- |
| Basic typing | `a Space` → 對, `oek Space` → 嘸, `mhu Space` → 精, `mhu 1` → 睛. Two commits in a row leave one clean string in the host. |
| Exact vs. preview | `aad` shows longer matches. Space leaves the pending roots available for correction, clicking a preview commits it, and Return commits literal `aad`. |
| Candidate order | `yneu` spans two pages. Page Down and `0` select the 11th result, 鷇. `mhuv` and `ewdv` honor exact rows. `,gr` demonstrates suffix fallback to γ. |
| Punctuation and wildcards | `, Space` → `，`, `[ Space` → `「`, `] Space` → `」`, and `' Space` → `、`. `a[b` includes 鈞 and 郎, and `cd]` includes 軔 and 蚪. |
| Homophone and Zhuyin | `'mnfo Space` opens homophones without inserting 瞎. `1` commits 蝦 and Space advances the results page. `';vu8 Space` opens Zhuyin matches and `';vu84 Space` limits results to fourth tone. |
| Modes | `,,ct Space` then `cofu Space` → 虾, and `,,t Space` restores 蝦. `,,sp Space` makes `feba Space` show `a` and wait for a shorter code. English input retains case, and Shift+Space toggles width for literal ASCII. |
| Host behavior | TextEdit and a browser text area replace marked roots on commit, preserve prior committed text on Esc, keep focus when a candidate is clicked, and accept ordinary shortcuts. Change focus during composition and check for stale candidates or duplicate insertion. |
| Installation | The signed bundle is arm64, is listed and enabled as `org.freeshiamy.inputmethod.macos`, and loads from the current user’s Input Methods directory. |

The target supports traditional-root input, character-level simplified output, English pass-through, and the local table’s symbol and kana codes. Separate simplified-root and Japanese modes require their own datasets. Custom-word editing, dedicated symbol browsing, and next-word suggestions are follow-on work. The existing table and its attribution are sufficient for the local build. Distribution would need a separate provenance review of the community and pronunciation tables.
