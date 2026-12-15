import Foundation

public struct SSEEvent: Equatable, Sendable {
    public let event: String?
    public let data: String
    public init(event: String?, data: String) { self.event = event; self.data = data }
}

/// Incremental Server-Sent Events parser working on raw bytes, so chunk boundaries may fall anywhere
/// (mid-line, mid-CRLF, mid-UTF-8 sequence). Empty lines dispatch events, which is why this does not use
/// `AsyncBytes.lines` (it drops them). An event still incomplete when the stream ends is discarded.
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var skipLineFeed = false
    private var eventName: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(_ chunk: Data) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in chunk {
            if skipLineFeed {
                skipLineFeed = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D: skipLineFeed = true; endLine(into: &events)
            case 0x0A: endLine(into: &events)
            default: line.append(byte)
            }
        }
        return events
    }

    private mutating func endLine(into events: inout [SSEEvent]) {
        defer { line.removeAll(keepingCapacity: true) }
        guard !line.isEmpty else {
            if !dataLines.isEmpty { events.append(SSEEvent(event: eventName, data: dataLines.joined(separator: "\n"))) }
            eventName = nil
            dataLines = []
            return
        }
        let text = String(decoding: line, as: UTF8.self)
        guard !text.hasPrefix(":") else { return }
        let field: String
        var value: String
        if let colon = text.firstIndex(of: ":") {
            field = String(text[..<colon])
            value = String(text[text.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = text
            value = ""
        }
        switch field {
        case "event": eventName = value
        case "data": dataLines.append(value)
        default: break
        }
    }
}
