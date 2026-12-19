import AppKit

@main
@MainActor
enum Main {
    static func main() {
        let args = CommandLine.arguments
        precondition(args.count >= 2)
        let app = NSApplication.shared
        let policy: NSApplication.ActivationPolicy = args[1] == "panel" ? .accessory : .prohibited
        if app.activationPolicy() != policy {
            precondition(app.setActivationPolicy(policy), "Could not set activation policy")
        }
        precondition(app.activationPolicy() == policy)
        let id = Bundle.main.bundleIdentifier!
        precondition(id.hasPrefix("dev.keimvm.SelectionSpike.") && NSHomeDirectory().contains("/Containers/\(id)/Data"))
        Task { @MainActor in
            do {
                switch args[1] {
                case "panel":
                    let trial = Trial(args.count > 2 ? Variant(rawValue: args[2])! : .reorder, manual: true)
                    try await trial.populate()
                    trial.show()
                    return
                case "test":
                    try await replay()
                case "seed", "bench", "profile":
                    try benchmark(mode: args[1], token: UUID(uuidString: args[2])!)
                default:
                    fatalError("Expected panel [current|order|reorder], test, seed, bench or profile")
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }
}
