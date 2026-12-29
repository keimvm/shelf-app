import Foundation
import Testing
@testable import Shelf

struct ToolSettingsTests {
    private let defaults = TestDefaults()
    private var preferences: Preferences { Preferences(defaults: defaults) }

    @Test func legacySettingsKeepOnlyTheHTMLFilenameAndTheExtensionChoice() {
        defaults.set(["htmlFilename": "page.html", "includesExtension": false,
                      "multiple": ["order": ["zip", "markdown"], "visible": []]] as [String: Any], forKey: "toolSettings")
        var tools = preferences.toolSettings
        #expect(tools == ToolSettings(showsScriptedPDFButton: false, htmlFilename: .page, includesExtension: false))
        tools.showsScriptedPDFButton = true
        preferences.toolSettings = tools
        #expect(preferences.toolSettings == tools)
    }

    @Test func invalidSettingsFallBackToDefaults() {
        defaults.set(["htmlFilename": "../unsafe", "includesExtension": 2, "showsScriptedPDFButton": 1] as [String: Any],
                     forKey: "toolSettings")
        #expect(preferences.toolSettings == ToolSettings())
    }
}
