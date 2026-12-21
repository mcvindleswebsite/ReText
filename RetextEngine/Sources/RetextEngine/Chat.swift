import Foundation

public enum Side: String, Codable, Hashable, Sendable { case sent, received }

/// Where a piece's original pixels live: a rect in one of the chat's images ("original", "filltop")
/// or a bundled asset ("asset:<name>").
public struct SpriteRef: Codable, Hashable, Sendable {
    public var image: String
    public var box: Box
    public var stripped = false          // a window onto the sent gradient
    public var sourceY: Int?             // row the box came from, when it differs from box.y0 (assets)
    public var circle = false            // round mask (reaction pills)
    public var clearPill = false         // repaint the reaction pill out of a bubble's bottom-left
    public var margin = 0                // background rows/cols kept around the visible thing
    public var unfade = false            // rows inside the header fade: divide the measured fade back out
}

public enum Content: Codable, Hashable, Sendable {
    case text(Side, String)                                   // "" = keep the imported pixels
    case photo(Side, String)                                  // image key
    case stack(Side, [String])
    case viewOnce(Side, opened: Bool)
    case voice(Side, seconds: Int, seed: UInt64, played: Bool, transcript: String?)
    case newMessages
    case profileIntro
    case other

    public var side: Side? {
        switch self {
        case .text(let s, _), .photo(let s, _), .stack(let s, _), .viewOnce(let s, _): return s
        case .voice(let s, _, _, _, _): return s
        default: return nil
        }
    }
    public var isMessage: Bool { side != nil }
}

/// How an imported piece sat in the screenshot, so unchanged neighbours keep their exact spacing.
public struct Orig: Codable, Hashable, Sendable {
    public var above: String?            // element id that was right above
    public var gap: Int
    public var tsAbove: String?          // for the timestamp drawn above this piece
    public var tsGap: Int?
    public var groupedAbove = false      // corner shapes baked into the sprite
    public var groupedBelow = false
}

public struct Piece: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var content: Content
    public var time: Date?
    public var reaction: String?          // emoji; "" keeps the imported pill
    public var edited = false
    public var sprite: SpriteRef?
    public var reactionSprite: SpriteRef?
    public var editedSprite: SpriteRef?
    public var editedGap: Int?
    public var orig: Orig?
    public var fill: RGB?                 // received bubble fill sampled on import

    public init(_ content: Content, time: Date? = nil) { self.content = content; self.time = time }
}

/// A whole conversation screen: fixed layers come from the template image, everything else is pieces.
public struct Chat: Codable, Hashable, Sendable {
    public var pieces: [Piece] = []
    public var now = Date()
    public var statusBar: StatusBar?
    public var username: String?
    public var profilePhoto: String?          // image key
    public var bottomGap: Int = 24
    public var timestampSprites: [String: SpriteRef] = [:]
    public var avatar: SpriteRef?
    public var introName: Box?                // relative to the profile intro sprite
    public var introAvatar: Box?
    public var xHeight: Double?               // bubble text x-height measured on import
    public var labelGray = RGB(162, 169, 180)
    public var receivedFill = RGB(37, 41, 46)

    public init() {}
}
