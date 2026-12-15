import Foundation

/// The expression forms a manifest is built from. Anything else is refused at parse time.
indirect enum ManifestExpr: Equatable {
    case string(String, interpolated: Bool)
    case integer(Int)
    case bool(Bool)
    case null
    case array([ManifestExpr])
    case name(String)
    /// `.member`
    case member(String)
    /// `base.member`
    case access(ManifestExpr, String)
    case call(ManifestExpr, [ManifestArgument])
    case binary(ManifestExpr, String, ManifestExpr)
}

struct ManifestArgument: Equatable {
    let label: String?
    let value: ManifestExpr
}

/// Recursive-descent parser over `ManifestToken`s. It builds expressions and records top-level declarations; it never
/// evaluates anything. Constructs it doesn't know throw `PackageManifestError.unreadable`.
struct ManifestParser {
    struct Declarations {
        var values: [String: ManifestExpr] = [:]
        var packageName: String?
        /// `for t in package.targets { t.swiftSettings += [ … ] }`: settings appended to every target.
        var allTargetSettings: [ManifestExpr] = []
    }

    /// Deepest nesting of `[`, `(` and call arguments, counting each `.member`, call and operator in a chain as a level. The
    /// expression tree is `indirect`, so its `==` and release recurse once per level; this keeps both far below the
    /// stack of the thread that parses.
    static let maxDepth = 64

    private let tokens: [ManifestToken]
    private var p = 0
    private var depth = 0
    private(set) var declarations = Declarations()

    private static let nonIOSPlatforms: Set<String> = ["macOS", "Linux", "Windows", "Android", "FreeBSD", "OpenBSD", "WASI", "Cygwin", "Haiku"]

    init(tokens: [ManifestToken]) { self.tokens = tokens }

    static func parse(source: String) throws -> Declarations {
        var parser = ManifestParser(tokens: try ManifestLexer.tokens(source))
        try parser.parseFile()
        return parser.declarations
    }

    private func fail(_ detail: String) -> PackageManifestError { .unreadable(detail) }

    private var current: ManifestToken? { p < tokens.count ? tokens[p] : nil }
    private func token(_ offset: Int) -> ManifestToken? { p + offset < tokens.count ? tokens[p + offset] : nil }

    private mutating func accept(_ text: String) -> Bool {
        if case .punct(let s)? = current, s == text { p += 1; return true }
        return false
    }

    private mutating func expect(_ text: String) throws {
        guard accept(text) else { throw fail("expected \(text)") }
    }

    private mutating func acceptKeyword(_ word: String) -> Bool {
        if case .identifier(let s)? = current, s == word { p += 1; return true }
        return false
    }

    // MARK: File

    private mutating func parseFile() throws {
        while let token = current {
            switch token {
            case .identifier("import"):
                p += 1
                guard case .identifier? = current else { throw fail("bad import") }
                p += 1
                while accept(".") { p += 1 }
            case .identifier("let"), .identifier("var"):
                p += 1
                try parseBinding()
            case .identifier("for"):
                try parseAllTargetsLoop()
            case .directive("if", let condition):
                try skipOSBlock(condition: condition)
            default:
                throw fail("unsupported statement")
            }
        }
    }

    private mutating func parseBinding() throws {
        guard case .identifier(let name)? = current else { throw fail("bad declaration") }
        p += 1
        if accept(":") { try skipType() }
        try expect("=")
        let value = try expression()
        declarations.values[name] = value
        if case .call(.name("Package"), _) = value { declarations.packageName = name }
    }

    /// `[CustomTarget]`, `Set<Trait>`, `KeyValuePairs<String, String>`: balanced until the `=`.
    private mutating func skipType() throws {
        var depth = 0
        while let t = current {
            if case .punct(let s) = t {
                if s == "=" && depth == 0 { return }
                if s == "[" || s == "<" || s == "(" { depth += 1 }
                if s == "]" || s == ">" || s == ")" { depth -= 1 }
            }
            p += 1
        }
        throw fail("bad type annotation")
    }

    /// A trailing `#if os(macOS)` (or any mix of non-iOS platforms) block after the package value is dropped, since
    /// it is false on iOS. Every other conditional is a manifest we can't evaluate.
    private mutating func skipOSBlock(condition: String) throws {
        guard declarations.packageName != nil, Self.isNonIOSOnly(condition) else { throw fail("#if \(condition)") }
        var depth = 0
        while let t = current {
            p += 1
            if case .directive(let kind, _) = t {
                switch kind {
                case "if": depth += 1
                case "endif": depth -= 1; if depth == 0 { return }
                case "else", "elseif": if depth == 1 { throw fail("#else after #if \(condition)") }
                default: break
                }
            }
        }
        throw fail("unterminated #if")
    }

    private static func isNonIOSOnly(_ condition: String) -> Bool {
        let parts = condition.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }
        return !parts.isEmpty && parts.allSatisfy { part in
            guard part.hasPrefix("os("), part.hasSuffix(")") else { return false }
            return nonIOSPlatforms.contains(String(part.dropFirst(3).dropLast()))
        }
    }

    /// `for t in package.targets { t.swiftSettings = t.swiftSettings ?? []; t.swiftSettings? += [ … ] }`
    private mutating func parseAllTargetsLoop() throws {
        p += 1
        guard case .identifier(let variable)? = current else { throw fail("bad for loop") }
        p += 1
        guard acceptKeyword("in"), acceptKeyword("package"), accept("."), acceptKeyword("targets"), accept("{") else {
            throw fail("unsupported for loop")
        }
        while !accept("}") {
            guard case .identifier(let owner)? = current, owner == variable else { throw fail("unsupported statement in for loop") }
            p += 1
            guard accept("."), acceptKeyword("swiftSettings") else { throw fail("unsupported statement in for loop") }
            if accept("=") {
                // `t.swiftSettings = t.swiftSettings ?? []`
                guard case .identifier(variable)? = current else { throw fail("unsupported assignment in for loop") }
                p += 1
                guard accept("."), acceptKeyword("swiftSettings"), accept("??"), accept("["), accept("]") else {
                    throw fail("unsupported assignment in for loop")
                }
            } else {
                _ = accept("?") || accept("!")
                if accept("+=") {
                    guard case .array(let items) = try expression() else { throw fail("unsupported settings in for loop") }
                    declarations.allTargetSettings += items
                } else if accept(".") {
                    guard acceptKeyword("append"), accept("(") else { throw fail("unsupported statement in for loop") }
                    if case .identifier("contentsOf")? = current { p += 2 }
                    let value = try expression()
                    try expect(")")
                    if case .array(let items) = value { declarations.allTargetSettings += items } else { declarations.allTargetSettings.append(value) }
                } else { throw fail("unsupported statement in for loop") }
            }
        }
    }

    // MARK: Expressions

    mutating func expression() throws -> ManifestExpr {
        let entry = depth
        defer { depth = entry }
        try descend()
        var left = try postfix()
        while case .punct(let op)? = current, ["+", "..<", "..."].contains(op) {
            p += 1
            try descend()
            left = .binary(left, op, try postfix())
        }
        return left
    }

    /// One more level of tree under construction; `expression()` gives the levels back when it returns.
    private mutating func descend() throws {
        depth += 1
        guard depth <= Self.maxDepth else { throw fail("it nests too deeply") }
    }

    private mutating func postfix() throws -> ManifestExpr {
        var expr = try primary()
        while true {
            if accept(".") {
                guard case .identifier(let name)? = current else { throw fail("bad member access") }
                p += 1
                try descend()
                expr = .access(expr, name)
            } else if case .punct("(")? = current, isCallable(expr) {
                let args = try arguments()
                try descend()
                expr = .call(expr, args)
            } else { return expr }
        }
    }

    private func isCallable(_ e: ManifestExpr) -> Bool {
        switch e {
        case .name, .member, .access: true
        default: false
        }
    }

    private mutating func primary() throws -> ManifestExpr {
        guard let t = current else { throw fail("unexpected end of file") }
        switch t {
        case .string(let value, let interpolated):
            p += 1
            return .string(value, interpolated: interpolated)
        case .number(let text):
            p += 1
            return .integer(Int(text.replacingOccurrences(of: "_", with: "")) ?? 0)
        case .identifier(let name):
            p += 1
            switch name {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "nil": return .null
            default: return .name(name)
            }
        case .punct("."):
            p += 1
            guard case .identifier(let name)? = current else { throw fail("bad member") }
            p += 1
            return .member(name)
        case .punct("["):
            p += 1
            var items: [ManifestExpr] = []
            if accept(":") { throw fail("dictionary literal") }
            while !accept("]") {
                items.append(try expression())
                if !accept(",") { try expect("]"); break }
            }
            return .array(items)
        case .punct("("):
            p += 1
            let inner = try expression()
            try expect(")")
            return inner
        case .punct("{"): throw fail("closure")
        case .directive(let kind, let condition): throw fail("#\(kind) \(condition)")
        case .punct(let s): throw fail("unexpected \(s)")
        }
    }

    private mutating func arguments() throws -> [ManifestArgument] {
        try expect("(")
        var args: [ManifestArgument] = []
        while !accept(")") {
            var label: String?
            if case .identifier(let name)? = current, case .punct(":")? = token(1) { label = name; p += 2 }
            args.append(ManifestArgument(label: label, value: try expression()))
            if !accept(",") { try expect(")"); break }
        }
        return args
    }
}
