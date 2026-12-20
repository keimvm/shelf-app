import Foundation
import Testing
@testable import Shelf

struct ToolSettingsTests {
    private let settings = TestDefaults()
    private var preferences: Preferences { Preferences(defaults: settings.defaults) }

    @Test func defaultsKeepExistingToolsAndRequireOptInForCopies() {
        let tools = preferences.toolSettings
        #expect(preferences.hidesWhenEmpty)
        #expect(tools.htmlFilename == .index)
        #expect(tools.includesExtension)
        #expect(tools.visible(for: .text) == [.text, .html])
        #expect(tools.visible(for: .multiple) == [.markdown, .zip])
        for input in ToolInput.allCases where input != .text && input != .multiple {
            #expect(tools.order(for: input) == (input == .web ? [.copyLink] : [.copyName]))
            #expect(tools.visible(for: input).isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func existingMarkdownSettingsStartWithZIPVisible(markdownVisible: Bool) {
        settings.defaults.set([
            "multiple": ["order": ["markdown"], "visible": markdownVisible ? ["markdown"] : []]
        ], forKey: "toolSettings")
        let tools = preferences.toolSettings
        #expect(tools.order(for: .multiple) == [.markdown, .zip])
        #expect(tools.visible(for: .multiple) == (markdownVisible ? [.markdown, .zip] : [.zip]))
        preferences.toolSettings = tools
        #expect(preferences.toolSettings == tools)
    }

    @Test func restoringAndResettingOneInputPreservesOtherInputsAndSharedOutput() {
        var tools = ToolSettings()
        tools.move(.html, to: 0, for: .text)
        tools.setVisible(false, tool: .html, for: .text)
        tools.setVisible(false, tool: .markdown, for: .multiple)
        tools.setVisible(true, tool: .copyLink, for: .web)
        tools.setVisible(true, tool: .copyName, for: .png)
        tools.htmlFilename = .preview
        tools.includesExtension = false
        preferences.toolSettings = tools
        preferences.hidesWhenEmpty = false
        #expect(!preferences.hidesWhenEmpty)
        var restored = preferences.toolSettings
        #expect(restored == tools)
        #expect(restored.visible(for: .text) == [.text])
        #expect(restored.visible(for: .jpeg).isEmpty)
        restored.setVisible(true, tool: .html, for: .text)
        #expect(restored.visible(for: .text) == [.html, .text])
        restored.reset(.text)
        #expect(restored.visible(for: .text) == [.text, .html])
        #expect(restored.visible(for: .multiple) == [.zip])
        #expect(restored.visible(for: .web) == [.copyLink])
        #expect(restored.visible(for: .png) == [.copyName])
        #expect(restored.htmlFilename == .preview)
        #expect(!restored.includesExtension)
    }

    @Test func invalidEditsAndDamagedDefaultsCannotEnableUnsupportedActionsOrSupplyPaths() {
        var tools = ToolSettings()
        tools.move(.text, to: -1, for: .text)
        tools.move(.html, to: 2, for: .text)
        tools.setVisible(true, tool: .html, for: .web)
        #expect(tools == ToolSettings())
        settings.defaults.set(0, forKey: "hidesWhenEmpty")
        settings.defaults.set([
            "htmlFilename": "../page.html", "includesExtension": 0,
            "text": ["order": ["html", "html"], "visible": ["text", "bad"]],
            "web": ["visible": ["html"]],
            "png": ["visible": ["copyName", "copyName"]],
            "txt": ["visible": ["copyName"]],
        ] as [String: Any], forKey: "toolSettings")
        tools.setVisible(true, tool: .copyName, for: .txt)
        #expect(preferences.toolSettings == tools)
        #expect(preferences.hidesWhenEmpty)
    }
}
