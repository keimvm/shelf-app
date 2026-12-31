import Testing
@testable import Shelf

struct PreferencesTests {
    /// "round" is the series of 0.4 that is gone. The menu bar once had a choice of its own.
    @Test(arguments: [
        ("wool", "classic", CatDesign.wool),
        ("crayon", "round", .crayon),
        ("matte", "round", .matte),
        ("round", "round", .classic),
        ("unknown", "classic", .classic),
        (nil, "round", .classic),
        (nil, nil, .classic),
    ] as [(String?, String?, CatDesign)])
    func aSeriesThatIsGoneBecomesTheStandardOne(shelf: String?, menu: String?, expected: CatDesign) {
        let defaults = TestDefaults()
        defaults.set(shelf, forKey: "catDesign")
        defaults.set(menu, forKey: "menuBarCatDesign")
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.catDesign == expected)
        #expect(defaults.object(forKey: "menuBarCatDesign") == nil)
        #expect(Preferences(defaults: defaults).catDesign == expected)
    }
}
