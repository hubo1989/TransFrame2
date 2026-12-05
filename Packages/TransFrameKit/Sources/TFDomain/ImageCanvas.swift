public enum CollageLayout: Sendable, Equatable, CaseIterable {
    case horizontal, vertical, grid

    public static let maximumInputs = 24
}

public enum SocialCanvasPreset: Sendable, Hashable, CaseIterable {
    case square, portrait, story

    public var pixelSize: PixelSize {
        switch self {
        case .square: PixelSize(width: 1080, height: 1080)
        case .portrait: PixelSize(width: 1080, height: 1350)
        case .story: PixelSize(width: 1080, height: 1920)
        }
    }
}
