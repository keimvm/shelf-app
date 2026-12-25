import AppKit

/// What AppKit tells a drop target: a drag from another app, unless it has a source.
@MainActor
final class TestDrag: NSObject, NSDraggingInfo {
    private let board: NSPasteboard
    /// How often the target has asked for the pasteboard. Before the drop it must not (N2).
    private(set) var pasteboardUses = 0
    var draggingPasteboard: NSPasteboard {
        pasteboardUses += 1
        return board
    }
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    var draggingSource: Any?
    let draggingSequenceNumber: Int
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ pasteboard: NSPasteboard, at location: NSPoint = .zero, sequence: Int = 1) {
        board = pasteboard
        draggingLocation = location
        draggingSequenceNumber = sequence
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
