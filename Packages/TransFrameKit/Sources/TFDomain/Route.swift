import Foundation

// MARK: - Routing (SPEC §02 §12)

public enum EditorFocus: String, Sendable, Equatable, Hashable { case ocr, translation }

public enum SettingsPage: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case general, engines, prompts, languages, shortcuts, annotations, privacy, ai, glossary, imageHost
}

/// Sub-section target inside a settings page (used to scroll directly to an entry such as Updates).
public enum SettingsSection: String, Sendable, Equatable, Hashable {
    case updates
}

public indirect enum AppRoute: Sendable, Equatable {
    case capture(CaptureIntent)
    case captureAfter(CaptureDelay)
    case captureWithRatio(CaptureAspectRatio)
    case pickColor
    case openImage(URL?)
    case openCollage(CollageLayout)
    case translateSelectedText
    case translateAndInsert
    case polishSelection
    case openEditor(SessionID, focus: EditorFocus?)
    case pin(SessionID)
    case restorePinInteractions, showAllPins
    case openHistory(HistoryQuery?)
    case openColorHistory
    case openSettings(SettingsPage?)
    case openOnboarding
    case openAbout
    case checkForUpdates
    case cancelMarkdownExport
    case quit
}

@MainActor
public protocol AppRouting: AnyObject {
    func route(_ route: AppRoute)
}
