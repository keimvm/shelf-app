import QuartzCore

/// Writes one JSON object per line for InputDriver.swift. Every process on the Mac shares the time since startup.
/// A line and its newline are a single write, because Peer also gets here off the main thread.
func writeEvent(_ event: String, _ values: [String: Any] = [:]) {
    var values = values
    values["event"] = event
    values["time"] = CACurrentMediaTime()
    let data = try! JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}
