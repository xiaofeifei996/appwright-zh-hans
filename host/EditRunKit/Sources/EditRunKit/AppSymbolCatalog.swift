import Foundation

/// Curated SF Symbol names offered by the Edit icon sheet.
public enum AppSymbolCatalog {
    public static let curated: [String] = [
        // Generic
        "app.fill", "square.grid.2x2.fill", "star.fill", "heart.fill", "bolt.fill", "flame.fill", "sparkles",
        "globe", "bookmark.fill", "flag.fill", "tag.fill", "crown.fill", "gift.fill", "lightbulb.fill",
        "puzzlepiece.fill", "cube.fill", "shippingbox.fill", "wand.and.stars", "target", "scope",
        // Productivity
        "checkmark.circle.fill", "list.bullet", "note.text", "doc.text.fill", "folder.fill", "tray.fill",
        "calendar", "clock.fill", "alarm.fill", "timer", "stopwatch.fill", "pencil", "pencil.and.outline",
        "paperclip", "link", "magnifyingglass", "chart.bar.fill", "chart.pie.fill", "chart.line.uptrend.xyaxis",
        "percent", "number", "plusminus", "function", "sum", "divide",
        // Communication
        "message.fill", "bubble.left.fill", "envelope.fill", "phone.fill", "video.fill", "bell.fill",
        "megaphone.fill", "person.fill", "person.2.fill", "person.3.fill", "hand.wave.fill", "at",
        // Media
        "photo.fill", "camera.fill", "music.note", "headphones", "mic.fill", "speaker.wave.2.fill",
        "play.fill", "film.fill", "tv.fill", "gamecontroller.fill", "paintbrush.fill", "paintpalette.fill",
        "book.fill", "books.vertical.fill", "newspaper.fill", "theatermasks.fill",
        // Nature & weather
        "sun.max.fill", "moon.fill", "cloud.fill", "cloud.rain.fill", "snowflake", "wind", "drop.fill",
        "leaf.fill", "tree.fill", "pawprint.fill", "fish.fill", "ladybug.fill", "tortoise.fill", "hare.fill",
        "mountain.2.fill", "water.waves",
        // Places & travel
        "house.fill", "building.2.fill", "map.fill", "location.fill", "airplane", "car.fill", "bus.fill",
        "bicycle", "tram.fill", "ferry.fill", "fuelpump.fill", "signpost.right.fill", "tent.fill",
        "suitcase.fill", "binoculars.fill", "compass.drawing",
        // Food & health
        "cup.and.saucer.fill", "fork.knife", "wineglass.fill", "birthday.cake.fill", "carrot.fill",
        "pills.fill", "cross.case.fill", "stethoscope", "heart.text.square.fill", "figure.run", "figure.walk",
        "dumbbell.fill", "bed.double.fill", "brain.head.profile", "lungs.fill", "waveform.path.ecg",
        // Money & shopping
        "creditcard.fill", "dollarsign.circle.fill", "banknote.fill", "cart.fill", "bag.fill", "basket.fill",
        "giftcard.fill", "wallet.pass.fill",
        // Tech & tools
        "gearshape.fill", "wrench.and.screwdriver.fill", "hammer.fill", "terminal.fill", "keyboard.fill",
        "cpu.fill", "memorychip.fill", "externaldrive.fill", "server.rack", "wifi", "antenna.radiowaves.left.and.right",
        "qrcode", "barcode", "lock.fill", "key.fill", "shield.fill", "eye.fill", "ear.fill",
        "battery.100", "flashlight.on.fill", "lightswitch.on.fill", "scissors", "ruler.fill", "level.fill",
        // Shapes
        "circle.fill", "square.fill", "triangle.fill", "diamond.fill", "hexagon.fill", "seal.fill",
    ]

    /// Names containing every whitespace-separated term of `query`, case-insensitively, with `.` read as a space.
    /// An empty query returns the whole catalog in its curated order.
    public static func search(_ query: String) -> [String] {
        let terms = normalize(query).split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return curated }
        return curated.filter { name in
            let haystack = normalize(name)
            return terms.allSatisfy(haystack.contains)
        }
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: ".", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
