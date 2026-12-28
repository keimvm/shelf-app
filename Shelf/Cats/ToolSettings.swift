/// The three forms have a fixed order. Showing the extra PDF button never runs scripts by itself.
struct ToolSettings: Equatable, Sendable {
    var showsScriptedPDFButton = false
    var htmlFilename: HTMLFilename = .index
    var includesExtension = true
}
