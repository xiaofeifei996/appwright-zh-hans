// Compiles one .xcstrings with EditRunKit's own compiler, the way the assembler does, for scripts/check-xcstrings-oracle.sh.
// Built together with host/EditRunKit/Sources/EditRunKit/Localization/StringsCatalogCompiler.swift (pure Foundation).
//   usage: xcstrings-ours <input.xcstrings> <output-directory>
// Writes <output-directory>/<lang>.lproj/<Table>.strings and .stringsdict, like `xcstringstool compile`.
import Foundation

@main
struct OursCLI {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else { FileHandle.standardError.write(Data("usage: xcstrings-ours <input> <output-dir>\n".utf8)); exit(64) }
        let input = URL(fileURLWithPath: arguments[1]), output = URL(fileURLWithPath: arguments[2])
        let table = input.deletingPathExtension().lastPathComponent
        do {
            let compiled = try StringsCatalogCompiler.compile(Data(contentsOf: input), path: input.lastPathComponent)
            for (language, tables) in compiled.perLanguage {
                let folder = output.appendingPathComponent("\(language).lproj")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try tables.strings.write(to: folder.appendingPathComponent("\(table).strings"))
                try tables.stringsdict?.write(to: folder.appendingPathComponent("\(table).stringsdict"))
            }
        } catch {
            FileHandle.standardError.write(Data("\((error as? LocalizedError)?.errorDescription ?? "\(error)")\n".utf8))
            exit(1)
        }
    }
}
