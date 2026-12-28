import AppKit
import Testing
@testable import Shelf

@MainActor
class ShelfAppearanceFixture: ShelfViewFixture {
    static let restored = "2件を戻しました"
    static let refused = "ペーストする内容がありません。コピーしてからもう一度試してください"

    var feedback: Set<String> {
        Set(messages).intersection([Self.restored, Self.refused, "1件追加しました", "1件受信しました", "2件受信しました"])
    }

    func succeed() {
        cat.beginOperation()
        cat.confirm(.restored(2, from: shelf.items.first?.id))
    }

    func refusePaste() throws {
        clipboard.board.clearContents()
        try controller.press("ペースト")
    }

    func fill() throws {
        try addText("本文", named: "a.txt")
        try addFile("b.pdf")
        try select(0)
    }
}

@MainActor
func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

@MainActor
func pixels(_ view: NSView) throws -> Data {
    let bitmap = try bitmap(view)
    return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerPlane)
}
