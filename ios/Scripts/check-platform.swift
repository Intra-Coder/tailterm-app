// Feed the evaluated SwiftPM manifest, so even a commented-out minimum fails.
import Foundation

struct Manifest: Decodable {
    struct Platform: Decodable {
        let platformName: String
        let version: String
    }
    let platforms: [Platform]
}

let project = try String(contentsOfFile: "ios/project.yml", encoding: .utf8)
let versions = project.components(separatedBy: .newlines).compactMap { line -> String? in
    let field = line.trimmingCharacters(in: .whitespaces)
    guard field.hasPrefix("iOS:") else { return nil }
    return String(field.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
}
guard versions.count == 1, let minimum = versions.first, !minimum.isEmpty else {
    print("Cannot read the iOS deployment target from ios/project.yml")
    exit(1)
}
let data = FileHandle.standardInput.readDataToEndOfFile()
let package = try JSONDecoder().decode(Manifest.self, from: data)
let actual = package.platforms.first { $0.platformName == "ios" }?.version
guard actual == minimum else {
    print("Expected iOS \(minimum) in Package.swift, found \(actual ?? "no iOS deployment target")")
    exit(1)
}
