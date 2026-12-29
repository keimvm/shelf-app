import Testing
@testable import Shelf

struct PreferencesTests {
    @Test(arguments: [
        ("classic", "round", CatDesign.classic),
        ("round", "classic", .round),
        (nil, "round", .round),
        ("unknown", "round", .round),
        ("round", "unknown", .round),
        ("unknown", "unknown", .classic),
    ] as [(String?, String, CatDesign)])
    func theShelfDesignTakesPrecedenceWhenCombiningOldChoices(shelf: String?, menu: String, expected: CatDesign) {
        let defaults = TestDefaults()
        defaults.set(shelf, forKey: "catDesign")
        defaults.set(menu, forKey: "menuBarCatDesign")
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.catDesign == expected)
        #expect(defaults.object(forKey: "menuBarCatDesign") == nil)
        #expect(Preferences(defaults: defaults).catDesign == expected)
    }
}
