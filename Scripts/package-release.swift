// Writes the SwiftPM package and the ZIPs of one release tag into a new directory.
// Scripts/publish-spm.sh is the script to run, it calls this one.
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func run(_ arguments: String...) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fail("Failed: \(arguments.joined(separator: " "))") }
    return String(decoding: data, as: UTF8.self)
}

guard CommandLine.arguments.count == 3 else {
    fail("Usage: swift Scripts/package-release.swift <version> <new-directory>")
}
let version = CommandLine.arguments[1]
guard try version.wholeMatch(of: Regex(#"[0-9]+\.[0-9]+\.[0-9]+"#)) != nil else {
    fail("Expected a release tag such as 4.4.0")
}
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let assets = output.appendingPathComponent("assets")
let package = output.appendingPathComponent("package")
let repo = "https://github.com/superuser404notfound/FFmpegBuild"
let commit = try run("git", "rev-parse", "--verify", "refs/tags/\(version)^{commit}").trimmingCharacters(in: .newlines)
var manifest = try run("git", "show", "\(commit):Package.swift")
let sources = try run("git", "ls-tree", "--name-only", "\(commit):Sources")
let frameworks = sources.split(separator: "\n").filter { $0.hasSuffix(".xcframework") }
guard !frameworks.isEmpty, manifest.components(separatedBy: ".binaryTarget(").count == frameworks.count + 1,
      let tests = try manifest.firstMatch(of: Regex(#"(?m)^        \.testTarget\(\n[^()]*^        \),?\n"#)) else {
    fail("Check the binary and test targets before packaging")
}
manifest.removeSubrange(tests.range)
guard !manifest.contains(".testTarget(") else { fail("Unexpected additional test target") }

let files = FileManager.default
guard !files.fileExists(atPath: output.path) else { fail("Output already exists: \(output.path)") }
for directory in [output, assets, package] {
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
}
let paths = try run("git", "ls-tree", "-r", "--name-only", commit, "LICENSES", "Sources/AetherFFmpegBuild")
for path in ["LICENSE", "BUILD-INFO.txt"] + paths.split(separator: "\n").map(String.init) {
    let destination = package.appendingPathComponent(path)
    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try run("git", "show", "\(commit):\(path)").write(to: destination, atomically: true, encoding: .utf8)
}
for framework in frameworks {
    let name = framework.dropLast(".xcframework".count)
    let local = #".binaryTarget(name: "\#(name)", path: "Sources/\#(framework)")"#
    guard manifest.contains(local) else { fail("Missing target: \(name)") }
    let archive = assets.appendingPathComponent("\(framework).zip")
    _ = try run("git", "-C", "Sources", "archive", "--format=zip", "--output=\(archive.path)", commit, "--", String(framework))
    let checksum = try run("swift", "package", "compute-checksum", archive.path).trimmingCharacters(in: .newlines)
    let url = "\(repo)/releases/download/\(version)/\(archive.lastPathComponent)"
    let remote = #".binaryTarget(name: "\#(name)", url: "\#(url)", checksum: "\#(checksum)")"#
    manifest = manifest.replacingOccurrences(of: local, with: remote)
}
try manifest.write(to: package.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
try """
# FFmpegBuild-SPM

The small SwiftPM package for [FFmpegBuild](\(repo)). Same frameworks, same version numbers, but a fresh
checkout downloads one release instead of the whole binary history.

```swift
.package(url: "https://github.com/superuser404notfound/FFmpegBuild-SPM", from: "\(version)")

// Target:
.product(name: "AetherFFmpegBuild", package: "FFmpegBuild-SPM")
```

Use this package or FFmpegBuild, never both in one app. They declare the same targets, so SwiftPM refuses to
resolve them together. Next to AetherEngine, your own line has to name the package your engine version uses.
Up to 7.87.0 that is FFmpegBuild, every later release uses this one.

The ZIPs hang on the [FFmpegBuild release](\(repo)/releases/tag/\(version)), and `Package.swift` holds their
checksums. This version was made from [`\(commit.prefix(9))`](\(repo)/tree/\(commit)). `Scripts/publish-spm.sh`
over there writes everything in this repository, so please send issues and changes to FFmpegBuild.

FFmpeg is LGPL-2.1-or-later, built without GPL parts. The build script, patches and source versions are in
FFmpegBuild at that commit, `BUILD-INFO.txt` lists what went in, and `LICENSES` has the other licenses.

""".write(to: package.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
