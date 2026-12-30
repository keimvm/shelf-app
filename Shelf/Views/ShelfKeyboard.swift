import AppKit
import Carbon.HIToolbox

/// What a key does while the shelf has the keyboard (F30). ⌘A, ⌘O and ⌘V come to `ShelfDropView`.
enum ShelfKey {
    case previousCard, nextCard, previousControl, nextControl
    case pick, look, menu, close

    init?(_ event: NSEvent) {
        let code = Int(event.keyCode)
        var modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        // The arrow keys report fn by themselves.
        if code == kVK_LeftArrow || code == kVK_RightArrow { modifiers.remove(.function) }
        switch (code, modifiers) {
        case (kVK_LeftArrow, []): self = .previousCard
        case (kVK_RightArrow, []): self = .nextCard
        case (kVK_Tab, .shift): self = .previousControl
        case (kVK_Tab, []): self = .nextControl
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): self = .pick
        case (kVK_Return, .control): self = .menu
        case (kVK_Space, []): self = .look
        case (kVK_Escape, []): self = .close
        default: return nil
        }
    }

    /// Whether holding the key down goes on.
    var repeats: Bool {
        switch self {
        case .previousCard, .nextCard, .previousControl, .nextControl: true
        case .pick, .look, .menu, .close: false
        }
    }
}

/// The card or the button that the keys act on. A card keeps the mark while the items around it come and go.
struct ShelfFocus {
    private(set) var card: ShelfItem.ID?
    private(set) weak var button: ShelfButton?
    /// A click says by itself what it was about, so it only leaves the place where the keys go on.
    private(set) var isShown = false
    private var order: [ShelfItem.ID] = []

    mutating func mark(_ id: ShelfItem.ID?) {
        card = id
        button = nil
        isShown = true
    }

    mutating func mark(_ button: ShelfButton) {
        self.button = button
        isShown = true
    }

    mutating func remember(_ id: ShelfItem.ID?) {
        card = id
        hide()
    }

    mutating func hide() {
        button = nil
        isShown = false
    }

    /// The mark of an item that was taken off goes to the one now in its place, or to the last one.
    mutating func follow(_ ids: [ShelfItem.ID]) {
        defer { order = ids }
        guard let card, !ids.contains(card) else { return }
        let remaining = Set(ids)
        let index = order.firstIndex(of: card) ?? order.endIndex
        self.card = order[index...].first(where: remaining.contains) ?? order[..<index].last(where: remaining.contains)
    }
}

/// Working on the shelf with the keys alone (F30). The first responder stays the view controller. Taking turns among the
/// controls is up to the shelf, as AppKit leaves buttons out unless keyboard navigation is on in System Settings.
extension ShelfViewController {
    /// Takes the keyboard and marks a card that is in view.
    func startKeyboard() {
        takeKeyboard()
        guard view.window?.isKeyWindow == true else { return }
        view.layoutSubtreeIfNeeded()
        let shown = cardsInView
        let place = quickLookPanel?.item.id ?? focus.card
        focus.mark(shown.first { $0 == place } ?? shown.first)
        settleFocus()
    }

    override func keyDown(with event: NSEvent) {
        guard view.window?.isKeyWindow == true, let key = ShelfKey(event) else { return super.keyDown(with: event) }
        guard key.repeats || !event.isARepeat else { return }
        if !perform(key) { super.keyDown(with: event) }
        settleFocus()
    }

    /// ⌃Tab does not come to `keyDown`. AppKit looks for something that it could be the shortcut of (verification.md §57).
    func switchCat(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        guard let onSwitch, Int(event.keyCode) == kVK_Tab, modifiers.subtracting(.shift) == .control else { return false }
        onSwitch(modifiers.contains(.shift) ? -1 : 1)
        return true
    }

    /// The context menu key of macOS. It is ⌃Return unless the user chose another one.
    override func showContextMenuForSelection(_ sender: Any?) {
        if !showCardMenu() { super.showContextMenuForSelection(sender) }
    }

    private func perform(_ key: ShelfKey) -> Bool {
        // The cards and buttons cannot be seen then.
        if cover != nil, key != .close { return true }
        switch key {
        case .previousCard: moveCard(by: -1)
        case .nextCard: moveCard(by: 1)
        case .previousControl: moveControl(by: -1)
        case .nextControl: moveControl(by: 1)
        case .pick:
            if press() { return true }
            guard let markedCard else { return false }
            select(markedCard, command: true)
        case .look:
            // A key meant for a button that has just gone is not about the selected card.
            if !press(), focus.button == nil { look() }
        case .menu:
            return showCardMenu()
        case .close: escape()
        }
        return true
    }

    /// The same order applies when another app has the keyboard and Esc comes through the shortcut.
    func escape() {
        if let quickLookPanel {
            quickLookPanel.close()
        } else if cover != nil {
            cover = nil
        } else if selection?.body.canGoBack == true {
            perform(.cancel)
        } else {
            onFold?()
        }
    }

    private var cardsInView: [ShelfItem.ID] { strip.indexesInView.map { shelf.items[$0].id } }

    /// The card with the mark, while the keys act on the cards.
    var markedCard: ShelfItem.ID? { focus.isShown && focus.button == nil ? focus.card : nil }

    /// An arrival scrolls to the end, just as a user can scroll away from the mark.
    func clearOffscreenMark() {
        guard let markedCard, let index = shelf.items.firstIndex(where: { $0.id == markedCard }),
              !strip.isInView(index) else { return }
        focus.remember(nil)
    }

    /// The tools come first, as they are about the cards that were just picked.
    private var controls: [ShelfButton] {
        tools.buttons + footer.buttons.filter(\.canBePressed)
    }

    private func moveCard(by step: Int) {
        if let quickLookPanel { return movePreview(quickLookPanel, by: step) }
        let ids = shelf.items.map(\.id)
        let next = focus.card.flatMap(ids.firstIndex).map { min(max(0, $0 + step), ids.count - 1) }
        guard let index = next ?? ids.firstIndex(where: { $0 == cardsInView.first }) else { return }
        strip.reveal(at: index)
        focus.mark(ids[index])
    }

    /// Look in the direction of the arrow. A file that was missing last time may be back now.
    private func movePreview(_ panel: ShelfQuickLookPanel, by step: Int) {
        let items = shelf.items
        guard let start = items.firstIndex(where: { $0.id == panel.item.id }) else { return }
        let end = step < 0 ? -1 : items.count
        let candidates = stride(from: start + step, to: end, by: step).map { items[$0] }.filter(\.supportsQuickLook)
        let next = shelf.firstPreview(in: candidates)
        // A change during the checks can close the preview or move a card.
        guard quickLookPanel === panel else { return }
        if let next {
            beginOperation()
            panel.show(next)
        }
        guard let index = shelf.items.firstIndex(where: { $0.id == panel.item.id }) else { return }
        strip.reveal(at: index)
        focus.mark(panel.item.id)
    }

    private func moveControl(by step: Int) {
        let controls = controls
        // The cards are one stop, before the first button.
        let cards = shelf.items.isEmpty ? 0 : 1
        let count = controls.count + cards
        let current = focus.button.flatMap(controls.firstIndex).map { $0 + cards } ?? (cards == 0 && step > 0 ? -1 : 0)
        let next = (current + step + count) % count
        if next < cards {
            let shown = cardsInView
            focus.mark(shown.first { $0 == focus.card } ?? shown.first)
        } else {
            let button = controls[next - cards]
            button.scrollToVisible(button.bounds)
            focus.mark(button)
        }
    }

    private func press() -> Bool {
        guard focus.isShown, let button = focus.button, controls.contains(button) else { return false }
        button.performClick(nil)
        return true
    }

    /// The card that Space and ⌘O are about. A file in the preview comes first, as that is what the user looks at.
    private var cardForKeys: ShelfItem.ID? {
        if let quickLookPanel { return quickLookPanel.item.id }
        guard let id = markedCard ?? (selectedIDs.count == 1 ? selectedIDs[0] : nil),
              let index = shelf.items.firstIndex(where: { $0.id == id }), strip.isInView(index) else { return nil }
        return id
    }

    private func look() {
        guard let id = cardForKeys, shelf.items.first(where: { $0.id == id })?.supportsQuickLook == true else { return }
        toggleQuickLook(id)
    }

    /// ⌘O does not come to `keyDown` either.
    func openWithKeys() {
        // The cards cannot be seen then.
        guard cover == nil, let id = cardForKeys else { return }
        openOriginal(id)
    }

    private func showCardMenu() -> Bool {
        guard let markedCard, let index = shelf.items.firstIndex(where: { $0.id == markedCard }) else { return false }
        strip.reveal(at: index)
        guard let card = cell(for: markedCard)?.view, let menu = menu(for: markedCard) else { return false }
        popUpMenu(menu, card)
        return true
    }

    /// Puts the focus on something that is there, after the keys or the items have changed what the shelf shows.
    func settleFocus() {
        focus.follow(shelf.items.map(\.id))
        guard focus.isShown else { return }
        if let button = focus.button, controls.contains(button) { return }
        if let card = focus.card ?? cardsInView.first { focus.mark(card) } else { focus.mark(footer.pasteButton) }
    }

    private func cell(for id: ShelfItem.ID) -> ShelfItemView? {
        collectionView.visibleItems().lazy.compactMap { $0 as? ShelfItemView }.first { $0.item?.id == id }
    }

    /// What the keys act on, for VoiceOver.
    var focusedElement: NSView? {
        focus.isShown ? focus.button ?? focus.card.flatMap(cell)?.view : nil
    }

    func showFocus() {
        for case let cell as ShelfItemView in collectionView.visibleItems() {
            cell.isMarked = markedCard != nil && cell.item?.id == markedCard
        }
        focusedButton = focus.isShown ? focus.button : nil
        if let focusedElement { NSAccessibility.post(element: focusedElement, notification: .focusedUIElementChanged) }
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === view.window { focus.hide() }
    }
}
