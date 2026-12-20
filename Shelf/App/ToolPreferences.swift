import Foundation

extension ToolSettings {
    var dictionary: [String: Any] {
        var result: [String: Any] = ["htmlFilename": htmlFilename.rawValue, "includesExtension": includesExtension]
        for input in ToolInput.allCases {
            result[input.rawValue] = [
                "order": order(for: input).map(\.rawValue),
                "visible": visible(for: input).map(\.rawValue),
            ]
        }
        return result
    }

    init(dictionary: [String: Any]) {
        self.init()
        if let name = dictionary["htmlFilename"] as? String, let filename = HTMLFilename(rawValue: name) {
            htmlFilename = filename
        }
        if let value = Preferences.boolean(dictionary["includesExtension"]) { includesExtension = value }
        for input in ToolInput.allCases {
            guard let saved = dictionary[input.rawValue] as? [String: Any] else { continue }
            let allowed = Set(input.tools.map(\.rawValue))
            let order = saved["order"] as? [String]
            if let order, order.count == allowed.count, Set(order) == allowed {
                for (index, tool) in order.compactMap(ShelfTool.init(rawValue:)).enumerated() {
                    move(tool, to: index, for: input)
                }
            }
            if let visible = saved["visible"] as? [String], visible.count == Set(visible).count,
               Set(visible).isSubset(of: allowed) {
                let legacyMultiple = input == .multiple && order == [ShelfTool.markdown.rawValue]
                for tool in input.tools where !legacyMultiple || tool != .zip {
                    setVisible(visible.contains(tool.rawValue), tool: tool, for: input)
                }
            }
        }
    }
}
