import Foundation

struct WebArchive: Decodable {
    struct Resource: Decodable {
        let WebResourceData: Data
    }
    let WebSubresources: [Resource]
}

do {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let archive = try PropertyListDecoder().decode(WebArchive.self, from: input)
    var files: [String: Data] = [:]
    for resource in archive.WebSubresources {
        let decoder = try NSKeyedUnarchiver(forReadingFrom: resource.WebResourceData)
        decoder.setClass(FileWrapper.self, forClassName: "MCFileWrapper")
        guard let file = decoder.decodeObject(of: FileWrapper.self, forKey: NSKeyedArchiveRootObjectKey),
              file.isRegularFile, let name = file.preferredFilename,
              let data = file.regularFileContents, files[name] == nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        files[name] = data
    }
    FileHandle.standardOutput.write(try PropertyListEncoder().encode(files))
} catch {
    FileHandle.standardError.write(Data("添付を読み取れません。\(error)\n".utf8))
    exit(1)
}
