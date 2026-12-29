import AppKit

/// User settings backed by `UserDefaults`.
final class Preferences {
    enum Appearance: String, CaseIterable {
        case system, light, dark

        var value: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    var appearance: Appearance {
        get { defaults.string(forKey: Key.appearance).flatMap(Appearance.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.appearance) }
    }

    var catDesign: CatDesign {
        get { defaults.string(forKey: Key.catDesign).flatMap(CatDesign.init(rawValue:)) ?? .classic }
        set { defaults.set(newValue.rawValue, forKey: Key.catDesign) }
    }

    private enum Key {
        static let appearance = "appearance"
        static let catDesign = "catDesign"
        static let retiredMenuBarCatDesign = "menuBarCatDesign"
        static let shakeEnabled = "shakeEnabled"
        static let shakeSensitivity = "shakeSensitivity"
        static let shelfColumns = "shelfColumns"
        static let cardSize = "cardSize"
        static let toolSettings = "toolSettings"
        static let hidesWhenEmpty = "hidesWhenEmpty"
        /// Still the 0.1 name, so a shortcut chosen then carries over.
        static let shelfHotKey = "newShelfHotKey"
        static let keyboardHotKey = "keyboardHotKey"
        static let retiredFinderSelection = "placesFinderSelection"
    }

    private let defaults: UserDefaults
    @MainActor lazy var previewFolders = PreviewFolders(defaults: defaults)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.shakeEnabled: true,
            Key.shakeSensitivity: ShakeSensitivity.standard.rawValue,
            Key.shelfHotKey: Self.dictionary(for: .shelfDefault),
        ])
        defaults.removeObject(forKey: Key.retiredFinderSelection)
        // Keep the shelf's choice when the two used to differ, or the menu bar's if it was the only choice.
        if defaults.string(forKey: Key.catDesign).flatMap(CatDesign.init(rawValue:)) == nil,
           let design = defaults.string(forKey: Key.retiredMenuBarCatDesign).flatMap(CatDesign.init(rawValue:)) {
            catDesign = design
        }
        defaults.removeObject(forKey: Key.retiredMenuBarCatDesign)
    }

    var isShakeEnabled: Bool {
        get { defaults.bool(forKey: Key.shakeEnabled) }
        set { defaults.set(newValue, forKey: Key.shakeEnabled) }
    }

    var shakeSensitivity: ShakeSensitivity {
        get { defaults.string(forKey: Key.shakeSensitivity).flatMap(ShakeSensitivity.init(rawValue:)) ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: Key.shakeSensitivity) }
    }

    /// Apply the persisted values both at startup and when the settings window changes one.
    @MainActor
    func apply(to shelf: ShelfController) {
        shelf.catDesign = catDesign
        shelf.layout = shelfLayout
        shelf.toolSettings = toolSettings
        shelf.hidesWhenEmpty = hidesWhenEmpty
    }

    var shelfLayout: ShelfLayout {
        get {
            var layout = ShelfLayout()
            if let number = Self.number(defaults.object(forKey: Key.shelfColumns)),
               let columns = Int(exactly: number), ShelfLayout.columnRange.contains(columns) {
                layout.columns = columns
            }
            if let value = defaults.string(forKey: Key.cardSize), let size = ShelfLayout.CardSize(rawValue: value) {
                layout.cardSize = size
            }
            return layout
        }
        set {
            defaults.set(newValue.columns, forKey: Key.shelfColumns)
            defaults.set(newValue.cardSize.rawValue, forKey: Key.cardSize)
        }
    }

    var toolSettings: ToolSettings {
        get { ToolSettings(dictionary: defaults.dictionary(forKey: Key.toolSettings) ?? [:]) }
        set { defaults.set(newValue.dictionary, forKey: Key.toolSettings) }
    }

    var hidesWhenEmpty: Bool {
        get { Self.boolean(defaults.object(forKey: Key.hidesWhenEmpty)) ?? true }
        set { defaults.set(newValue, forKey: Key.hidesWhenEmpty) }
    }

    /// The global shortcut that shows and hides the shelf (F12). Stored as an empty dictionary when the user
    /// chose none, so that the registered default does not come back.
    @MainActor
    var shelfHotKey: HotKey? {
        get { hotKey(forKey: Key.shelfHotKey) }
        set { set(newValue, forKey: Key.shelfHotKey) }
    }

    /// The global shortcut that starts and ends the work with the keys (F30). There is none until the user chooses one,
    /// as it would take the combination from the other apps.
    @MainActor
    var keyboardHotKey: HotKey? {
        get { hotKey(forKey: Key.keyboardHotKey) }
        set { set(newValue, forKey: Key.keyboardHotKey) }
    }

    @MainActor
    private func hotKey(forKey key: String) -> HotKey? {
        guard let dictionary = defaults.dictionary(forKey: key),
              let keyCode = Self.number(dictionary["keyCode"]).flatMap(UInt16.init(exactly:)),
              let modifiers = Self.number(dictionary["modifiers"]).flatMap(UInt.init(exactly:))
        else { return nil }
        let hotKey = HotKey(keyCode: keyCode, modifiers: NSEvent.ModifierFlags(rawValue: modifiers))
        guard hotKey.modifiers.rawValue == modifiers, hotKey.isValid else { return nil }
        return hotKey
    }

    private func set(_ hotKey: HotKey?, forKey key: String) {
        defaults.set(hotKey.map(Self.dictionary(for:)) ?? [:], forKey: key)
    }

    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func dictionary(for hotKey: HotKey) -> [String: Int] {
        ["keyCode": Int(hotKey.keyCode), "modifiers": Int(hotKey.modifiers.rawValue)]
    }
}
