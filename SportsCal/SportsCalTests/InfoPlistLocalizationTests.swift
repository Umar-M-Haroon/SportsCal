import XCTest
@testable import Scoreline

/// 3.8 shipped named "CFBundleDisplayName" in English: an InfoPlist.xcstrings entry
/// with no value compiles to its own key. Every localized Info.plist value must be
/// real text, in every language the app ships.
final class InfoPlistLocalizationTests: XCTestCase {
    func testAppNameIsScoreline() {
        let name = Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
        XCTAssertEqual(name, "Scoreline")
    }

    func testNoLocalizedInfoPlistValueIsItsOwnKey() throws {
        let lprojs = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertFalse(lprojs.isEmpty)
        for lang in lprojs {
            guard let url = Bundle.main.url(forResource: "InfoPlist", withExtension: "strings",
                                            subdirectory: nil, localization: lang),
                  let table = NSDictionary(contentsOf: url) as? [String: String] else { continue }
            for (key, value) in table {
                XCTAssertNotEqual(key, value, "\(lang).lproj/InfoPlist.strings: \(key) has no value")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespaces).isEmpty, "\(lang): \(key) is empty")
            }
        }
    }
}
