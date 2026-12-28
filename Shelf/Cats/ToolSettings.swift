/// The three forms have a fixed order. Only the output options are preferences.
struct ToolSettings: Equatable, Sendable {
    var htmlFilename: HTMLFilename = .index
    var includesExtension = true
}
