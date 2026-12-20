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

    private enum Key {
        static let finderServiceBookmark = "finderServiceBookmark"
        static let offeredFinderShortcut = "offeredFinderShortcut"
        static let appearance = "appearance"
        static let shakeEnabled = "shakeEnabled"
        static let shakeSensitivity = "shakeSensitivity"
        static let shelfColumns = "shelfColumns"
        static let cardSize = "cardSize"
        static let toolSettings = "toolSettings"
        static let hidesWhenEmpty = "hidesWhenEmpty"
        /// Still the 0.1 name, so a shortcut chosen then carries over.
        static let shelfHotKey = "newShelfHotKey"
        /// Settings of earlier versions that no longer exist; removed so that nothing is left behind.
        static let retired = ["placesFinderSelection"]
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.shakeEnabled: true,
            Key.shakeSensitivity: ShakeSensitivity.standard.rawValue,
            Key.shelfHotKey: Self.dictionary(for: .shelfDefault),
        ])
        Key.retired.forEach(defaults.removeObject(forKey:))
    }

    var finderServiceBookmark: Data? {
        get { defaults.data(forKey: Key.finderServiceBookmark) }
        set { defaults.set(newValue, forKey: Key.finderServiceBookmark) }
    }

    func takeFinderSetupOffer() -> Bool {
        guard !defaults.bool(forKey: Key.offeredFinderShortcut), finderServiceBookmark == nil else { return false }
        defaults.set(true, forKey: Key.offeredFinderShortcut)
        return true
    }

    var isShakeEnabled: Bool {
        get { defaults.bool(forKey: Key.shakeEnabled) }
        set { defaults.set(newValue, forKey: Key.shakeEnabled) }
    }

    var shakeSensitivity: ShakeSensitivity {
        get { defaults.string(forKey: Key.shakeSensitivity).flatMap(ShakeSensitivity.init(rawValue:)) ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: Key.shakeSensitivity) }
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
        get {
            guard let dictionary = defaults.dictionary(forKey: Key.shelfHotKey),
                  let keyCode = Self.number(dictionary["keyCode"]).flatMap(UInt16.init(exactly:)),
                  let modifiers = Self.number(dictionary["modifiers"]).flatMap(UInt.init(exactly:))
            else { return nil }
            let hotKey = HotKey(keyCode: keyCode, modifiers: NSEvent.ModifierFlags(rawValue: modifiers))
            guard hotKey.modifiers.rawValue == modifiers, hotKey.isValid else { return nil }
            return hotKey
        }
        set { defaults.set(newValue.map(Self.dictionary(for:)) ?? [:], forKey: Key.shelfHotKey) }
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
