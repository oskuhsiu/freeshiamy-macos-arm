# Native macOS input method research

## Architecture

InputMethodKit is the macOS interface for a system input method. The background app creates an `IMKServer`, which creates a controller per input session. The bundle’s `InputMethodConnectionName` and `InputMethodServerControllerClass` tell macOS how to reach the server and find the controller. An explicit Objective-C runtime name on the Swift controller lets InputMethodKit instantiate it using that metadata. The iOS extension’s text document proxy and Android’s `InputMethodService` supply mobile lifecycle and UI behavior, while their table-driven engines supply the typing reference. [Apple InputMethodKit](https://developer.apple.com/documentation/inputmethodkit) · [IMKServer initialization](https://developer.apple.com/documentation/inputmethodkit/imkserver/init(name:bundleidentifier:)) · [IMKInputController](https://developer.apple.com/documentation/inputmethodkit/imkinputcontroller) · [Apple’s iOS keyboard guide](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards)

The macOS architecture has three parts. The shared Swift dictionary stores ordered exact and prefix matches, reverse codes, Zhuyin readings, and the OpenCC character map. Each controller owns its own composition and candidate selection. A nonactivating AppKit panel displays the active session’s candidates and follows the caret. This keeps candidate clicks in the original text client. [Apple IMKServerInput protocol](https://developer.apple.com/documentation/inputmethodkit/imkserverinput) · [Apple NSPanel](https://developer.apple.com/documentation/appkit/nspanel)

## Text input lifecycle

| Event | Controller behavior |
| --- | --- |
| An accepted root or deletion | Update the engine and replace the client’s marked string. Compute the selection offset in UTF-16. Refresh or hide the candidate panel according to the new state. |
| A committed candidate | Insert the committed string using the client’s text-input API, which replaces the marked roots. Reset the current composition and hide its candidates. |
| Escape | Clear the marked string and candidate panel. Preserve previously committed text. |
| Client asks to commit composition | Resolve remaining literal roots once. Dismiss a pending lookup and close its panel. |
| Client deactivates | Hide its panel and clear its session state. A subsequent client gets an independent composition. |
| Unsupported event or app shortcut | Return the appropriate unhandled result so the client receives the original event. No passive keyboard monitoring is needed. |

Use `IMKTextInput` for the input method’s client calls. Apple’s `NSTextInputClient` documentation describes the host side of the marked-text, insertion, and caret protocols. Test hosts explicitly where range and focus behavior can differ. [Apple composition update callback](https://developer.apple.com/documentation/inputmethodkit/imkinputcontroller/updatecomposition()) · [Apple NSTextInputClient](https://developer.apple.com/documentation/appkit/nstextinputclient)

## Bundle and installation

The app uses `org.freeshiamy.inputmethod.macos` as both bundle and source ID, declares `zh-Hant`, and is built as arm64 for local installation. It targets macOS 12 or later at build time. Actual compatibility depends on the host operating systems exercised during verification. A user-local bundle belongs in `~/Library/Input Methods`. The SDK’s `TextInputSources.h` documents registration with `TISRegisterInputSource`, discovery by source ID using `TISCreateInputSourceList`, and enabling and selecting through `TISEnableInputSource` and `TISSelectInputSource`. Apple’s current UI path is **System Settings → Keyboard → Text Input → Edit**, followed by selection from the menu bar’s input menu. [Apple Text Input Source Services reference](https://leopard-adc.pepas.com/documentation/TextFonts/Reference/TextInputSourcesReference/TextInputSourcesReference.pdf#page=14) · [Apple input-source setup](https://support.apple.com/en-by/guide/mac-help/-mchlp1406/mac)

On the tested macOS 27.0 build `26A428`, registration made FreeShiamy appear in the **Traditional Chinese** Add dialog. The enable request returned success while the input source remained disabled. The installer reports the observed status and points to the Add dialog when macOS requires manual activation. [Keyman report on macOS 27 activation](https://github.com/keymanapp/keyman/issues/16704)

Verification needs three kinds of evidence. Engine checks establish lookup and key behavior. Bundle checks establish the arm64 executable, signed resources, and registration metadata. A registered-source test in a real text client establishes marked text, candidate selection, commit behavior, and host shortcut compatibility.

## Build and verification notes

Use Xcode Command Line Tools on Apple Silicon. `./scripts/build.sh` produces `dist/FreeShiamy.app` and the installer helper. `./scripts/install.sh` installs the bundle and requests activation. In the Codex workspace sandbox, the build script was run with `--disable-sandbox` for SwiftPM's nested subprocess sandbox. The workspace filesystem sandbox still applied.

### Swift Testing

The dictionary and composition tests use Swift Testing and require a Swift 6 or later toolchain that includes it. The Swift 5.9 tools declaration in `Package.swift` specifies the manifest version. With a full Xcode installation selected and a Swift 6 toolchain, run `swift test` from the repository root. [Swift 6 toolchain and Swift Testing](https://www.swift.org/blog/announcing-swift-6/#swift-testing)

On the verified standalone Command Line Tools installation with Apple Swift 6.4.2, run the following from the repository root. It uses the Testing framework installed with the tools, loads its macro library explicitly, and runs the Swift Testing suite.

```sh
freeshiamy_clt_dir="$(xcode-select -p)"
mkdir -p .build/ModuleCache
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
  swift test --disable-sandbox --manifest-cache local --disable-xctest \
  -Xswiftc -load-plugin-library \
  -Xswiftc "$freeshiamy_clt_dir/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

The arm64 build and strict signature verification passed. A separate native-controller smoke test passed with AppKit key events and a mock text client. The source was installed, enabled, and detected on macOS 27.0. The automated live TextEdit test received raw letters, so it did not establish TextEdit commit or candidate-window behavior. Browser testing is outstanding. ABC was restored after the test.
