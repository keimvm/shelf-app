import Foundation
import Testing
@testable import Shelf

struct ToolSettingsTests {
    private let defaults = TestDefaults()
    private var preferences: Preferences { Preferences(defaults: defaults) }

    @Test func legacyAssignmentsDoNotHideOrReorderTheForms() {
        defaults.set(["htmlFilename": "page.html", "includesExtension": false,
                      "multiple": ["order": ["markdown", "zip"], "visible": []]] as [String: Any], forKey: "toolSettings")
        let tools = preferences.toolSettings
        #expect(tools.htmlFilename == .page && !tools.includesExtension)
        #expect(!tools.showsScriptedPDFButton)
        #expect(ShelfForm.allCases == [.pdf, .zip, .text])
        preferences.toolSettings = tools
        #expect(preferences.toolSettings == tools)
    }

    @Test func invalidSettingsFallBackToDefaults() {
        defaults.set(["htmlFilename": "../unsafe", "includesExtension": 2, "showsScriptedPDFButton": 1] as [String: Any],
                     forKey: "toolSettings")
        #expect(preferences.toolSettings == ToolSettings())
    }
}
