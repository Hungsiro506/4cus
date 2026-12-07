import XCTest
@testable import Fourcus

final class WatchSettingsTests: XCTestCase {
    func testEachProviderHasItsOwnKeychainEntry() {
        let names = WatchModelProvider.allCases.map(\.secretName)
        XCTAssertEqual(Set(names).count, WatchModelProvider.allCases.count)
    }

    func testDefaultModelsMatchThePlan() {
        XCTAssertEqual(WatchModelProvider.gemini.defaultModelID, "gemini-3.5-flash-lite")
        XCTAssertEqual(WatchModelProvider.anthropic.defaultModelID, "claude-haiku-5-5")
        XCTAssertEqual(WatchModelProvider.openai.defaultModelID, "gpt-6-luna")
    }

    func testDefaultSettingsUseGemini() {
        let settings = AppSettings()
        XCTAssertEqual(settings.watchProvider, .gemini)
        XCTAssertEqual(settings.watchModelID, "gemini-3.5-flash-lite")
    }

    func testKeysRoundTripThroughTheSecretStore() throws {
        let store = InMemorySecretStore()
        try store.set("abc", for: WatchModelProvider.gemini.secretName)
        XCTAssertEqual(store.get(WatchModelProvider.gemini.secretName), "abc")
        XCTAssertNil(store.get(WatchModelProvider.openai.secretName))
        store.remove(WatchModelProvider.gemini.secretName)
        XCTAssertNil(store.get(WatchModelProvider.gemini.secretName))
    }
}
