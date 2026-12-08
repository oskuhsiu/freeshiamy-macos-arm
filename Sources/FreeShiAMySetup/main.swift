import Carbon
import Foundation

private enum Action: String {
    case status, register, select
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
}

private func check(_ status: OSStatus, _ operation: String) {
    guard status == noErr else { fail("\(operation) failed (OSStatus \(status)).") }
}

private func source(withID identifier: String) -> TISInputSource? {
    let filter = [kTISPropertyInputSourceID as String: identifier] as CFDictionary
    return (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first
}

private func flag(_ property: CFString, on inputSource: TISInputSource) -> Bool {
    guard let value = TISGetInputSourceProperty(inputSource, property) else { return false }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
}

private let arguments = CommandLine.arguments
guard arguments.count == 3, let action = Action(rawValue: arguments[1]) else {
    fail("Usage: FreeShiAMySetup {status|register|select} /path/to/FreeShiamy.app")
}

private let location = URL(fileURLWithPath: arguments[2], isDirectory: true)
guard let bundle = Bundle(url: location),
      let identifier = bundle.object(forInfoDictionaryKey: "TISInputSourceID") as? String else {
    fail("Could not read the input source ID from \(location.path).")
}
let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "FreeShiamy"

if action == .register {
    check(TISRegisterInputSource(location as CFURL), "Registering the input source")
}
guard var inputSource = source(withID: identifier) else {
    fail("macOS did not list \(identifier). Sign out and back in, then check Keyboard → Input Sources.")
}

let enabledProperty = kTISPropertyInputSourceIsEnabled!
if action != .status && !flag(enabledProperty, on: inputSource) {
    check(TISEnableInputSource(inputSource), "Enabling the input source")
    inputSource = source(withID: identifier) ?? inputSource
}
if action == .select {
    guard flag(enabledProperty, on: inputSource) else {
        fail("Add \(displayName) in System Settings → Keyboard → Text Input → Edit → + before selecting it.")
    }
    check(TISSelectInputSource(inputSource), "Selecting the input source")
    inputSource = source(withID: identifier) ?? inputSource
}

let selectedProperty = kTISPropertyInputSourceIsSelected!
print("\(identifier) registered, enabled=\(flag(enabledProperty, on: inputSource)), selected=\(flag(selectedProperty, on: inputSource))")
if action == .register && !flag(enabledProperty, on: inputSource) {
    print("Add \(displayName) under Traditional Chinese in System Settings → Keyboard → Text Input → Edit → +.")
}
