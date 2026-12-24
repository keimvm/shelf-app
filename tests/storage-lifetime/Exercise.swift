import Foundation

@MainActor
func exercise(_ storage: TemporaryStorage) throws {
    let name = ProcessInfo.processInfo.environment["TRIAL_NAME"]!
    let directory = try storage.directory()
    #if SHELF_02
    try Data(name.utf8).write(to: directory.appendingPathComponent(name))
    #else
    _ = try storage.write(Data(name.utf8), named: name)
    #endif
    FileHandle.standardOutput.write(Data((directory.path + "\n").utf8))
    _ = readLine()
}
