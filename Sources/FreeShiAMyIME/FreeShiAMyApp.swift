import AppKit
import FreeShiAMyCore
import InputMethodKit

enum DictionaryResources {
    static let dictionary = Result {
        try BoshiamyDictionary(
            table: read("freeshiamy", extension: "cin"),
            phonetics: read("cht_spells", extension: "cin"),
            simplified: read("TSCharacters", extension: "txt", subdirectory: "opencc")
        )
    }

    private static func read(_ name: String, extension fileExtension: String, subdirectory: String? = nil) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: fileExtension, subdirectory: subdirectory) else {
            let resource = "\(name).\(fileExtension)"
            let path = subdirectory.map { "\($0)/\(resource)" } ?? resource
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
}

@main
@MainActor
enum FreeShiAMyApp {
    static func main() {
        guard let identifier = Bundle.main.bundleIdentifier,
              let connection = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
              let className = Bundle.main.object(forInfoDictionaryKey: "InputMethodServerControllerClass") as? String,
              NSClassFromString(className) == FreeShiAMyInputController.self else {
            NSLog("FreeShiamy could not read its input method bundle metadata.")
            exit(EXIT_FAILURE)
        }

        if case let .failure(error) = DictionaryResources.dictionary {
            NSLog("FreeShiamy could not load its bundled dictionaries: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }

        let application = NSApplication.shared
        guard let server = IMKServer(name: connection, bundleIdentifier: identifier) else {
            NSLog("FreeShiamy could not start its input method server.")
            exit(EXIT_FAILURE)
        }

        withExtendedLifetime(server) {
            application.run()
        }
    }
}
