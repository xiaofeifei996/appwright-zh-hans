import Foundation

public enum ToolCall: Equatable, Sendable {
    case listFiles
    case readFile(name: String)
    case writeFile(name: String, contents: String)
    /// Replaces exact text in an existing Swift file; the edits apply in order, all or nothing. The name is validated.
    case editFile(name: String, edits: [FileEdit])
    case deleteFile(name: String)
    case build
    /// Sets the app's home-screen icon: an SF Symbol and one of the palette's tints.
    /// `name` is already cleaned (`AgentAppName.clean`); nil when the agent gave none.
    case setAppIcon(symbol: String, tint: AppTint, name: String?)
    /// Renames the app when the user asks. `name` is already cleaned (`AgentAppName.clean`).
    case renameApp(name: String)
    /// Changes one of the project's compiler settings. The key is known and the value already passed that key's validation.
    case setBuildSetting(BuildSettings.Key, String)
    /// The runner handles this itself; the tool-use id isn't known to the validator, so the runner makes the batch.
    case askUser([AgentQuestion])
    /// The runner handles this too: it asks the user, or answers at once when the project already approved the domain.
    case requestNetworkAccess(NetworkAccessRequest)
    /// Launches the built app, watches it for `seconds` (already clamped) and reports how it behaved.
    /// `screenshot` asks for an image of the app's screen near the end of the window.
    /// `steps` (already parsed) are driven in the guest once the window ends; empty means launch and watch only.
    case run(seconds: Int, screenshot: Bool = false, steps: [AgentRunStep] = [])
    /// Reads one topic of the bundled design guide; the runner checks the topic, as the provider owns that message.
    case designGuide(topic: String)
    /// Looks up one Apple docs page by its DocC path (already validated and normalised).
    case appleDocs(path: String)
    /// Writes a non-Swift project file (data, text or base64-encoded binary). Name and encoding are already validated.
    case writeAsset(name: String, contents: String, encoding: AssetEncoding)
    /// Downloads an https URL into the project's assets. The runner handles it; the URL is checked by the downloader.
    case downloadAsset(url: String, name: String)
    /// Reads a web page (or one slice of it). The runner handles it; the URL is checked by the fetcher.
    case readPage(url: String, slice: PageSlice)
    /// Searches the web. The runner handles it; the tool is only offered when a Brave key is set.
    case webSearch(query: String)
    /// Shows one of the user's attachments again. The runner caps these; the name is already a plain name.
    case viewAttachment(name: String)
    /// Copies an attachment into the project's assets, optionally under another name. Both names are plain names.
    case addToApp(attachment: String, as: String?)
    /// Adds a Swift package from GitHub; the executor resolves, downloads and checks it. `version` is tool syntax or nil.
    case addPackage(url: String, version: String?)
    case removePackage(name: String)
    /// Searches the project's Swift files and text assets. The query is already validated.
    case grepFiles(GrepQuery)
    /// Replaces the project's notes (`agent/notes.md`). Already within the byte cap.
    case updateNotes(String)
}

/// How `write_asset`'s `contents` are encoded.
public enum AssetEncoding: String, Equatable, Sendable, CaseIterable {
    case text, base64
}

/// The tools offered to the model. Parameters are required strings unless said otherwise, and the schemas are
/// generated from the same table the validator checks against so the two can't drift apart.
public enum AgentTools {
    struct Parameter {
        enum Kind: String { case string, integer, boolean, array }
        let name: String
        let description: String
        let kind: Kind
        let isRequired: Bool
        /// The array's `items` schema; set only for `.array`, whose contents the tool's own case checks.
        let items: JSONValue?
        /// The only values a string parameter takes, sent as the schema's `enum`.
        let allowedValues: [String]?
        init(_ name: String, _ description: String, kind: Kind = .string, isRequired: Bool = true, items: JSONValue? = nil,
             allowedValues: [String]? = nil) {
            self.name = name; self.description = description; self.kind = kind; self.isRequired = isRequired; self.items = items
            self.allowedValues = allowedValues
        }
    }

    struct Definition {
        let name: String
        let description: String
        let parameters: [Parameter]
    }

    /// `run`'s window: the default and the clamp the validator applies.
    static let runDefaultSeconds = 5
    static let runSecondsRange = 2...30

    static let runStepsDescription = "Optional. Up to \(AgentRunSteps.maxSteps) steps to drive the app once the seconds have passed, "
        + "each answered with its status and the element list after it. Name an element by its [n] id and its label "
        + "from the latest element list. Ops: tap {id, label}; scroll {id?, label?, dir: up|down}; "
        + "type {id, label?, text, clear?} (inserts the text; clear empties the field first); back; "
        + "wait {ms, 1 to \(AgentRunSteps.waitRange.upperBound)}; shot (an image of the screen now). "
        + "An image of the final screen comes back too; at most 3 images per run."

    /// One step's shape. The validator checks each op's fields itself (`AgentRunSteps.parse`).
    static let runStepSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "op": .object(["type": .string("string"), "enum": .array(["tap", "scroll", "type", "back", "wait", "shot"].map(JSONValue.string))]),
            "id": .object(["type": .string("integer"), "description": .string("The element's [n] in the latest element list.")]),
            "label": .object(["type": .string("string"), "description": .string("The element's text as the latest list shows it.")]),
            "dir": .object(["type": .string("string"), "enum": .array([.string("up"), .string("down")])]),
            "text": .object(["type": .string("string")]),
            "clear": .object(["type": .string("boolean")]),
            "ms": .object(["type": .string("integer")]),
        ]),
        "required": .array([.string("op")]),
        "additionalProperties": .bool(false),
    ])

    /// One `edit_file` edit's shape. The validator checks it again (`ToolValidator.edits`).
    static let editSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "old_text": .object(["type": .string("string"), "description": .string("The exact text to replace, copied from the file.")]),
            "new_text": .object(["type": .string("string"), "description": .string("The text to put in its place.")]),
            "replace_all": .object(["type": .string("boolean"), "description": .string("true to replace every match; false to require exactly one match (the usual case).")]),
        ]),
        "required": .array([.string("old_text"), .string("new_text"), .string("replace_all")]),
        "additionalProperties": .bool(false),
    ])

    static let definitions: [Definition] = [
        Definition(name: "list_files",
                   description: "List the project's Swift files, in order.",
                   parameters: []),
        Definition(name: "read_file",
                   description: "Return the full contents of one project file.",
                   parameters: [Parameter("name", fileNameDescription)]),
        Definition(name: "write_file",
                   description: "Create a file, or replace it if it exists, with the given complete contents.",
                   parameters: [Parameter("name", fileNameDescription), Parameter("contents", "The complete new file contents.")]),
        Definition(name: editFileName,
                   description: "Change part of an existing Swift file: each edit replaces old_text, which must match the file exactly (spaces and line breaks included) and only once, with new_text. Edits apply in order, each to the result of the one before, and all or nothing. Use it to change existing files; use write_file for new files or near-total rewrites.",
                   parameters: [Parameter("name", fileNameDescription),
                                Parameter("edits", "The replacements, in order. Include enough surrounding lines in old_text to match exactly once, or pass replace_all true to replace every match (false otherwise).",
                                          kind: .array, items: editSchema)]),
        Definition(name: "delete_file",
                   description: "Delete one project file.",
                   parameters: [Parameter("name", fileNameDescription)]),
        Definition(name: "build",
                   description: "Compile the current files on the device. Returns success, or the compiler errors as file:line:col: error: message.",
                   parameters: []),
        Definition(name: "set_app_icon",
                   description: "Name the app and set its icon on the home screen: a short name, an SF Symbol and a tint. Call it once, when you create a new app, with a name and an icon.",
                   parameters: [Parameter("symbol", "An SF Symbol name that suits the app, such as cloud.sun.fill or checkmark.seal.fill."),
                                Parameter("tint", "One of: \(tintNames)."),
                                Parameter("name", "A short home-screen name for the app: one or two words, at most \(AgentAppName.maxLength) characters, Title Case, no 'App' suffix, e.g. Fingerpaint, Habit Streak, Moon Phase.", isRequired: false)]),
        Definition(name: renameAppName,
                   description: "Rename the app. Call it only when the user explicitly asks to rename the app or gives it a new name. The new name shows on the home-screen label after the next build.",
                   parameters: [Parameter("name", "The new home-screen name: one or two words, at most \(AgentAppName.maxLength) characters, Title Case, no 'App' suffix.")]),
        Definition(name: setBuildSettingName,
                   description: "Change one of the project's compiler settings. Use it when a build fails because of a setting, such as Swift 6 data-race errors or a missing compilation condition, then tell the user what you changed and why. The next build uses the new value.",
                   parameters: [Parameter("key", "The setting to change.", allowedValues: BuildSettings.Key.allCases.map(\.rawValue)),
                                Parameter("value", "swift_version: 5 or 6. strict_concurrency: minimal, targeted or complete (Swift 6 always uses complete). optimization: debug or release. custom_flags: compilation condition names such as SHOW_DEBUG_MENU, separated by spaces or commas; the complete list; replaces the current flags, so include the ones to keep; an empty string clears them.")]),
        Definition(name: "run",
                   description: "Launch the app from the last successful build and watch it. Returns running (healthy for the whole window), crashed (with the reason and top frames), launch_failed, stopped_by_user or unavailable, plus the app's recent output (print goes there). The user sees the app open full-screen while it runs. Needs a successful build with no edits since.",
                   parameters: [Parameter("seconds", "How long to watch the app, 2 to 30. Default 5. Time before steps start.", kind: .integer, isRequired: false),
                                Parameter("screenshot", "true to also get an image of the app's screen (taken just before the window ends) and a list of its on-screen elements. Costs about 1.5k tokens: use it once after building or changing UI, not on every run. Default false.", kind: .boolean, isRequired: false),
                                Parameter("steps", runStepsDescription, kind: .array, isRequired: false, items: runStepSchema)]),
        Definition(name: "design_guide",
                   description: "Read one topic of the built-in iOS design guide: principles and the SwiftUI idioms that carry them out. Read overview first when creating a new app, then the topics that fit it. Topics: \(designGuideSlugs).",
                   parameters: [Parameter("topic", "A topic name from the list in the description, such as overview.")]),
        Definition(name: "apple_docs",
                   description: "Look up one page of Apple's live documentation (SwiftUI API or the Human Interface Guidelines) and return it as text, with links to related pages. Use it to check an API's shape or availability, not by habit.",
                   parameters: [Parameter("path", "A documentation path such as documentation/swiftui/button or design/human-interface-guidelines/buttons. Follow the paths listed under Topics and See also on a page to go deeper.")]),
        Definition(name: "write_asset",
                   description: "Create or replace a non-Swift project file (JSON, text, CSV, a string table, or a small binary as base64) that the app loads from its bundle. The name may be a path with folders, which stay in the bundle. Up to 1 MB per call.",
                   parameters: [Parameter("name", assetNameDescription),
                                Parameter("contents", "The complete file contents."),
                                Parameter("encoding", "text (default) for the contents as written, or base64 for binary data.", isRequired: false)]),
        Definition(name: "download_asset",
                   description: "Download a file from an https URL into the project's assets: up to 10 MB per file, 50 MB per project, 10 downloads per request. The user sees each download. Only public servers work.",
                   parameters: [Parameter("url", "The https URL of the file."), Parameter("name", assetNameDescription)]),
        Definition(name: viewAttachmentName,
                   description: "Look at one of the user's attached files: an image comes back as an image, a text file (json, csv, txt, md) as text up to 64 KB. Other kinds can't be viewed. \(maxAttachmentViews) calls per request.",
                   parameters: [Parameter("name", "The attachment's file name, as shown under Attachments by list_files or in the user's message.")]),
        Definition(name: addToAppName,
                   description: "Copy one of the user's attached files into the app's assets so the app can load it from its bundle with Bundle.main. Attachments are only references until you do this. \(maxAddToApp) calls per request.",
                   parameters: [Parameter("attachment", "The attachment's file name, as shown under Attachments by list_files or in the user's message."),
                                Parameter("as", "A different asset path for the copy (it may include folders, such as Images/logo.png), with the same kind of extension. Defaults to the attachment's name.", isRequired: false)]),
        Definition(name: addPackageName,
                   description: "Add a Swift package from GitHub to the app: Appwright downloads it, resolves what it needs and checks that it can be built here, then you can import it. Only pure-Swift packages work; C, C++ and Objective-C code, resources, binary targets, macros and plugins are refused with the reason. Returns the package's name, version, license and the import line. \(maxPackageAdds) calls per request.",
                   parameters: [Parameter("url", "The package's GitHub URL, https://github.com/<owner>/<repo>."),
                                Parameter("version", "1.2.3 for exactly that release, from: 1.2.0 for that or a newer release of the same major version, or a range such as 1.0.0..<2.0.0. Defaults to the newest release.", isRequired: false)]),
        Definition(name: removePackageName,
                   description: "Remove a package you added, and any package only it needed. Code that imports it will no longer build.",
                   parameters: [Parameter("name", "The package's name, as shown under Packages by list_files, such as swift-algorithms.")]),
        Definition(name: readPageName,
                   description: "Read a public web page as compact text. With only url you get the title, an outline of the page's sections with their sizes, and the start of the page. Then pass section (a number from the outline) to read one section, query to get the best-matching passages, or links: true for the page's links. Pass at most one of section, query and links. HTML, plain text, Markdown and JSON up to 2 MB; pages that need JavaScript can't be read. \(maxPageReads) calls per request.",
                   parameters: [Parameter("url", "The https URL of the page."),
                                Parameter("section", "A section number from the outline, starting at 1.", kind: .integer, isRequired: false),
                                Parameter("query", "Words to look for; returns the best-matching passages of the page.", isRequired: false),
                                Parameter("links", "true to list the page's links instead of its text.", kind: .boolean, isRequired: false)]),
        Definition(name: grepFilesName,
                   description: "Search the project's Swift files and text assets for a word or pattern and return matching lines as File.swift:42: line, at most 50. Case-insensitive; set regex for a regular expression. Use it to find where a symbol is defined or used before editing a large project, instead of reading every file.",
                   parameters: [Parameter("pattern", "The text to look for, or a regular expression (at most 200 characters) when regex is true."),
                                Parameter("file", "Search only this file, such as ContentView.swift.", isRequired: false),
                                Parameter("regex", "true to treat pattern as a regular expression. Default false.", kind: .boolean, isRequired: false),
                                Parameter("max_results", "How many matching lines to return, 1 to \(GrepFiles.defaultMaxResults). Default \(GrepFiles.defaultMaxResults).", kind: .integer, isRequired: false)]),
        Definition(name: updateNotesName,
                   description: "Replace the project's notes, a short file that every later request and new chat starts with: the app's purpose, key decisions, data model, and anything the user asked you to remember. Send the complete new notes, at most \(ProjectNotes.maxBytes) bytes, and never put secrets in them.",
                   parameters: [Parameter("contents", "The complete notes, in Markdown. Empty clears them.")]),
        Definition(name: webSearchName,
                   description: "Search the web and return up to 5 results, each a title, a URL and a short snippet. Read a result with read_page. \(maxWebSearches) searches per request.",
                   parameters: [Parameter("query", "The search words, at most 400 characters.")]),
    ]

    static let grepFilesName = "grep_files"
    public static let editFileName = "edit_file"
    static let updateNotesName = "update_notes"
    static let renameAppName = "rename_app"
    static let setBuildSettingName = "set_build_setting"
    static let addPackageName = "add_package"
    static let removePackageName = "remove_package"
    /// Per-request cap on `add_package` (failed calls count), enforced by the runner and stated to the model.
    public static let maxPackageAdds = 5
    static let readPageName = "read_page"
    static let viewAttachmentName = "view_attachment"
    static let addToAppName = "add_to_app"
    /// Per-request caps on the attachment tools, enforced by the runner and stated to the model.
    public static let maxAttachmentViews = 10
    public static let maxAddToApp = 10
    static let webSearchName = "web_search"
    /// Per-request caps on the web tools, enforced by the runner and stated to the model.
    public static let maxPageReads = 10
    public static let maxWebSearches = 5

    static let designGuideSlugs = DesignGuideCatalog.topics.map(\.slug).joined(separator: ", ")

    static let tintNames = AppTint.allCases.map(\.rawValue).joined(separator: ", ")

    static let assetNameDescription = "A file path of 1 to \(AssetPath.maxDepth) parts separated by \"/\", such as Sounds/click.caf (folders are created as needed and kept in the app bundle). "
        + "Each part is up to \(AssetName.maxLength) letters, digits, underscores, dots or hyphens, not starting with a dot, and the file name ends with one of these extensions: "
        + AssetKind.extensions.keys.sorted().joined(separator: ", ") + "."

    static let fileNameDescription = "A plain file name such as ContentView.swift: letters, digits and underscores, ending in .swift."

    /// The tools sent with `strict: true` (schema-guaranteed input): file writes, assets, packages, `run` with its
    /// nested steps, and `ask_user`'s nested questions. The API allows 20 strict tools, so the no-argument and
    /// single-plain-string tools stay non-strict; their input is validated on our side anyway.
    static let strictToolNames = Set(strictToolPriority)

    /// The strict tools, most important first. When a request's strict schemas exceed the API's optional or union
    /// parameter budget (`StrictSchemaBudget`), `ClaudeRequest` demotes from the end of this list.
    static let strictToolPriority: [String] = [
        "write_file", editFileName, "run", AskUser.name, ReviewFindings.toolName, "set_app_icon", "write_asset",
        "download_asset", addToAppName, addPackageName, readPageName, grepFilesName,
    ]

    /// Larger is lower priority; a name outside the policy ranks last.
    static func strictPriority(of name: String) -> Int { strictToolPriority.firstIndex(of: name) ?? strictToolPriority.count }

    /// The tools that compile the project (`run` builds first).
    static let buildToolNames: Set<String> = ["build", "run"]

    /// Every tool name the model may call.
    static let toolNames = definitions.map(\.name) + [AskUser.name, RequestNetworkAccess.name]

    /// The tools without web search, which needs the user's Brave key.
    public static var specs: [ToolSpec] { specs(webSearch: false) }

    /// `web_search` is offered only when a key exists. read_page needs none.
    /// `build` and `run` are left out when `buildAvailable` is false: without the iOS SDK nothing can compile.
    public static func specs(webSearch: Bool, buildAvailable: Bool = true) -> [ToolSpec] {
        definitions
            .filter { webSearch || $0.name != webSearchName }
            .filter { buildAvailable || !buildToolNames.contains($0.name) }
            .map(spec(for:)) + [AskUser.spec, RequestNetworkAccess.spec]
    }

    private static func spec(for def: Definition) -> ToolSpec {
        ToolSpec(name: def.name, description: def.description, inputSchema: .object([
            "type": .string("object"),
            "properties": .object(def.parameters.map { p in
                .init(key: p.name, value: .object([JSONValue.Member(key: "type", value: .string(p.kind.rawValue)),
                                                   .init(key: "description", value: .string(p.description))]
                    + (p.items.map { [.init(key: "items", value: $0)] } ?? [])
                    + (p.allowedValues.map { [.init(key: "enum", value: .array($0.map { .string($0) }))] } ?? [])))
            }),
            "required": .array(def.parameters.filter(\.isRequired).map { .string($0.name) }),
            "additionalProperties": .bool(false),
        ]))
    }
}

public struct ToolInputError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public enum ToolValidator {
    /// The number as an `Int` only if it is exactly one (`6`, `6.0` and `6e0` are; `5.7` and `1e30` are not).
    private static func exactInteger(_ value: JSONValue) -> Int? {
        guard case .number(let literal) = value, let number = Double(literal), number.isFinite else { return nil }
        return Int(exactly: number)
    }

    /// Checks a tool call's input against its schema. The message is written for the model to act on.
    public static func validate(name: String, input: JSONValue?) -> Result<ToolCall, ToolInputError> {
        if name == AskUser.name { return AskUser.validate(input).map(ToolCall.askUser) }
        if name == RequestNetworkAccess.name { return RequestNetworkAccess.validate(input).map(ToolCall.requestNetworkAccess) }
        guard let definition = AgentTools.definitions.first(where: { $0.name == name }) else {
            return .failure(ToolInputError("Unknown tool \"\(name)\". Available tools: "
                + AgentTools.toolNames.joined(separator: ", ") + "."))
        }
        guard let input else {
            return .failure(ToolInputError("The input for \(name) was truncated or was not valid JSON, "
                + "most likely because the output limit was reached. Send a smaller file, or split it across files."))
        }
        guard case .object(let members) = input else {
            return .failure(ToolInputError("The input for \(name) must be a JSON object."))
        }

        let allowed = definition.parameters.map(\.name)
        if let extra = members.first(where: { !allowed.contains($0.key) }) {
            return .failure(ToolInputError("Unexpected key \"\(extra.key)\" for \(name). Allowed keys: \(allowed.isEmpty ? "none" : allowed.joined(separator: ", "))."))
        }
        var strings: [String: String] = [:]
        var integers: [String: Int] = [:]
        var booleans: [String: Bool] = [:]
        var arrays: [String: JSONValue] = [:]
        for parameter in definition.parameters {
            guard let value = members.first(where: { $0.key == parameter.name })?.value else {
                if parameter.isRequired { return .failure(ToolInputError("Missing required key \"\(parameter.name)\" for \(name).")) }
                continue
            }
            switch parameter.kind {
            case .string:
                guard let string = value.stringValue else {
                    return .failure(ToolInputError("Key \"\(parameter.name)\" for \(name) must be a string."))
                }
                strings[parameter.name] = string
            case .integer:
                guard let integer = Self.exactInteger(value) else {
                    return .failure(ToolInputError("Key \"\(parameter.name)\" for \(name) must be an integer."))
                }
                integers[parameter.name] = integer
            case .boolean:
                guard case .bool(let flag) = value else {
                    return .failure(ToolInputError("Key \"\(parameter.name)\" for \(name) must be true or false."))
                }
                booleans[parameter.name] = flag
            case .array:
                arrays[parameter.name] = value
            }
        }

        if let fileName = strings["name"] {
            switch name {
            case "write_asset", "download_asset":
                if case .failure(let error) = assetPath(fileName) { return .failure(error) }
            case AgentTools.viewAttachmentName:
                if !AssetName.isPlainName(fileName) { return .failure(Self.badAttachmentName(fileName)) }
            case "read_file", "delete_file":
                if !isValidFileName(fileName), case .failure = assetPath(fileName) {
                    return .failure(ToolInputError("\"\(fileName)\" is not a valid file name. Use a Swift file (letters, digits and underscores followed by .swift, no folders) or an asset path such as Sounds/click.caf."))
                }
            case "write_file", AgentTools.editFileName:
                if !isValidFileName(fileName) {
                    return .failure(ToolInputError("\"\(fileName)\" is not a valid file name. Use letters, digits and underscores followed by .swift, with no folders."))
                }
            case AgentTools.renameAppName:
                break
            default:
                break  // set_app_icon's and rename_app's name is an app name, cleaned below
            }
        }
        switch name {
        case AgentTools.updateNotesName:
            let contents = strings["contents"]!
            guard contents.utf8.count <= ProjectNotes.maxBytes else {
                return .failure(ToolInputError(ProjectNotes.Error.tooLarge(bytes: contents.utf8.count).localizedDescription))
            }
            return .success(.updateNotes(contents))
        case AgentTools.grepFilesName:
            let query = GrepQuery(pattern: strings["pattern"]!, file: strings["file"], isRegex: booleans["regex"] ?? false,
                                  maxResults: min(max(integers["max_results"] ?? GrepFiles.defaultMaxResults, 1), GrepFiles.defaultMaxResults))
            if let file = query.file, !isValidFileName(file), case .failure = assetPath(file) {
                return .failure(ToolInputError("\"\(file)\" is not a valid file name. Use a Swift file (no folders) or an asset path such as Decks/deck.json."))
            }
            return GrepFiles.validate(query).map { .failure($0) } ?? .success(.grepFiles(query))
        case AgentTools.viewAttachmentName: return .success(.viewAttachment(name: strings["name"]!))
        case AgentTools.addToAppName:
            let attachment = strings["attachment"]!
            if !AssetName.isPlainName(attachment) { return .failure(Self.badAttachmentName(attachment)) }
            if let rename = strings["as"], case .failure(let error) = assetPath(rename) {
                return .failure(error)
            }
            return .success(.addToApp(attachment: attachment, as: strings["as"]))
        case "write_asset":
            let raw = strings["encoding"] ?? AssetEncoding.text.rawValue
            guard let encoding = AssetEncoding(rawValue: raw) else {
                return .failure(ToolInputError("\"\(raw)\" is not a valid encoding. Use text or base64."))
            }
            return .success(.writeAsset(name: strings["name"]!, contents: strings["contents"]!, encoding: encoding))
        case "download_asset": return .success(.downloadAsset(url: strings["url"]!, name: strings["name"]!))
        case "set_app_icon":
            guard let tint = AppTint(rawValue: strings["tint"]!) else {
                return .failure(ToolInputError("\"\(strings["tint"]!)\" is not a valid tint. Use one of: \(AgentTools.tintNames)."))
            }
            var name: String?
            if let raw = strings["name"] {
                guard let cleaned = AgentAppName.clean(raw) else {
                    return .failure(ToolInputError("\"\(raw)\" is not a usable app name. Give one or two plain words, such as Fingerpaint, or leave name out."))
                }
                name = cleaned
            }
            return .success(.setAppIcon(symbol: strings["symbol"]!, tint: tint, name: name))
        case AgentTools.renameAppName:
            guard let cleaned = AgentAppName.clean(strings["name"]!) else {
                return .failure(ToolInputError("\"\(strings["name"]!)\" is not a usable app name. Give one or two plain words, at most \(AgentAppName.maxLength) characters, such as Tides."))
            }
            return .success(.renameApp(name: cleaned))
        case AgentTools.setBuildSettingName:
            if isSDKKey(strings["key"]!) {
                return .failure(ToolInputError("The iOS SDK can't be changed by the agent. Ask the user to change it in Build Settings; it may need a download they approve."))
            }
            guard let key = BuildSettings.Key(rawValue: strings["key"]!) else {
                return .failure(ToolInputError("\"\(strings["key"]!)\" is not a build setting. Use one of: "
                    + BuildSettings.Key.allCases.map(\.rawValue).joined(separator: ", ") + "."))
            }
            do { _ = try BuildSettings.default.setting(key, to: strings["value"]!) } catch {
                return .failure(ToolInputError(error.localizedDescription))
            }
            return .success(.setBuildSetting(key, strings["value"]!))
        case AgentTools.readPageName: return readPage(strings: strings, integers: integers, links: booleans["links"] ?? false)
        case AgentTools.webSearchName:
            let query = strings["query"]!.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return .failure(ToolInputError("The query for web_search is empty. Give the words to search for.")) }
            return .success(.webSearch(query: query))
        case AgentTools.addPackageName:
            let url = strings["url"]!.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return .failure(ToolInputError("The url for add_package is empty. Give the package's GitHub URL.")) }
            let version = strings["version"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(.addPackage(url: url, version: version?.isEmpty == false ? version : nil))
        case AgentTools.removePackageName:
            let name = strings["name"]!.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .failure(ToolInputError("The name for remove_package is empty. Give a name from the Packages list.")) }
            return .success(.removePackage(name: name))
        case "design_guide": return .success(.designGuide(topic: strings["topic"]!))
        case "apple_docs":
            return DocsPath.validate(strings["path"]!).map(ToolCall.appleDocs(path:))
        case "run":
            let range = AgentTools.runSecondsRange
            let seconds = min(max(integers["seconds"] ?? AgentTools.runDefaultSeconds, range.lowerBound), range.upperBound)
            switch AgentRunSteps.parse(arrays["steps"]) {
            case .success(let steps): return .success(.run(seconds: seconds, screenshot: booleans["screenshot"] ?? false, steps: steps))
            case .failure(let error): return .failure(ToolInputError("Invalid steps for run: \(error.message) Nothing was launched."))
            }
        case "list_files": return .success(.listFiles)
        case "read_file": return .success(.readFile(name: strings["name"]!))
        case "write_file": return .success(.writeFile(name: strings["name"]!, contents: strings["contents"]!))
        case AgentTools.editFileName: return edits(arrays["edits"]).map { .editFile(name: strings["name"]!, edits: $0) }
        case "delete_file": return .success(.deleteFile(name: strings["name"]!))
        default: return .success(.build)
        }
    }

    /// `edit_file`'s edits: a non-empty array of `{old_text, new_text, replace_all}` objects with no other keys.
    /// Whether each edit matches is the executor's check (`FileEdits`), as it needs the file.
    private static func edits(_ value: JSONValue?) -> Result<[FileEdit], ToolInputError> {
        guard case .array(let items)? = value, !items.isEmpty else {
            return .failure(ToolInputError("edits for edit_file must be a non-empty array of {old_text, new_text} objects."))
        }
        var edits: [FileEdit] = []
        for (offset, item) in items.enumerated() {
            let shape = "Edit \(offset + 1) for edit_file must be an object with string old_text and new_text "
                + "and boolean replace_all (false unless every match should change), with no other keys."
            guard case .object(let members) = item,
                  members.allSatisfy({ ["old_text", "new_text", "replace_all"].contains($0.key) }),
                  let old = item["old_text"]?.stringValue, let new = item["new_text"]?.stringValue else {
                return .failure(ToolInputError(shape))
            }
            guard case .bool(let replaceAll)? = item["replace_all"] else { return .failure(ToolInputError(shape)) }
            edits.append(FileEdit(oldText: old, newText: new, replaceAll: replaceAll))
        }
        return .success(edits)
    }

    private static func badAttachmentName(_ name: String) -> ToolInputError {
        ToolInputError("\"\(name)\" is not a valid attachment name. Use a name from the Attachments list, with no folders.")
    }

    /// A key naming the iOS SDK in any spelling (`sdk_version`, `sdkVersion`, `sdk`, `ios_sdk`): the person picks the SDK, since a
    /// change can need a download they approve.
    private static func isSDKKey(_ key: String) -> Bool {
        let letters = key.lowercased().filter(\.isLetter)
        return ["sdk", "sdkversion", "iossdk", "iossdkversion"].contains(letters)
    }

    private static func readPage(strings: [String: String], integers: [String: Int], links: Bool) -> Result<ToolCall, ToolInputError> {
        let url = strings["url"]!.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: url), parsed.host != nil, parsed.scheme?.lowercased() == "https" else {
            return .failure(ToolInputError("\"\(url)\" is not a valid https URL. Give the full address, starting with https://."))
        }
        let query = strings["query"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if query?.isEmpty == true { return .failure(ToolInputError("The query for read_page is empty. Give words to look for, or leave query out.")) }
        let chosen = [query != nil, integers["section"] != nil, links].filter { $0 }.count
        guard chosen <= 1 else {
            return .failure(ToolInputError("Pass at most one of section, query and links to read_page, not several."))
        }
        if let section = integers["section"] {
            guard section >= 1 else { return .failure(ToolInputError("section must be 1 or more; the outline numbers sections from 1.")) }
            return .success(.readPage(url: url, slice: .section(section)))
        }
        if let query { return .success(.readPage(url: url, slice: .query(query))) }
        return .success(.readPage(url: url, slice: links ? .links : .outline))
    }

    /// `^[A-Za-z0-9_]+\.swift$`, checked by hand so there is no regex dependency.
    /// The path rules with nothing existing to collide with. The executor repeats the check with the project's files and
    /// its executable name, which only it knows.
    private static func assetPath(_ path: String) -> Result<AssetName.Validated, ToolInputError> {
        AssetPath.validate(path, existingFiles: [], existingFolders: [], swiftFiles: [], executableName: nil)
    }

    static func isValidFileName(_ name: String) -> Bool {
        let suffix = ".swift"
        guard name.hasSuffix(suffix) else { return false }
        let stem = name.dropLast(suffix.count)
        return !stem.isEmpty && stem.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A) || $0.value == 0x5F
        }
    }
}
