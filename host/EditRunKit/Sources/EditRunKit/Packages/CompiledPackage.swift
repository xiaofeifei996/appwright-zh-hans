import Foundation

/// One package module a build compiled (cached ones aren't listed): "Compiling <name> (index of total)".
public struct CompiledPackage: Codable, Equatable, Sendable {
    public let name: String
    public let index: Int
    public let total: Int
    public let milliseconds: Int
    public init(name: String, index: Int, total: Int, milliseconds: Int) {
        self.name = name; self.index = index; self.total = total; self.milliseconds = milliseconds
    }
}
