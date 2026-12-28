import Foundation

extension ToolSettings {
    var dictionary: [String: Any] {
        ["htmlFilename": htmlFilename.rawValue, "includesExtension": includesExtension]
    }

    init(dictionary: [String: Any]) {
        self.init()
        if let name = dictionary["htmlFilename"] as? String, let filename = HTMLFilename(rawValue: name) {
            htmlFilename = filename
        }
        if let value = Preferences.boolean(dictionary["includesExtension"]) { includesExtension = value }
    }
}
