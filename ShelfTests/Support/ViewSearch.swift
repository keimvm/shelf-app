import AppKit

extension NSView {
    var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }

    func descendants<View>(of type: View.Type) -> [View] { descendants.compactMap { $0 as? View } }

    /// What can be read in it.
    var texts: [String] {
        descendants(of: NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    /// The button with this title, or with this label for VoiceOver.
    func button(_ name: String) -> NSButton? {
        descendants(of: NSButton.self).first { $0.title == name || $0.accessibilityLabel() == name }
    }
}
