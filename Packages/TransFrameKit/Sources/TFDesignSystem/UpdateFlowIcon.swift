import SwiftUI

// MARK: - Update flow icon (HUBO-71)

/// Presentation of the shared update icon. Hosts map their update state onto this value; the icon itself has no
/// knowledge of Sparkle or the domain so it can be reused by Settings and the status bar menu alike.
public struct UpdateIconState: Equatable {
    public enum Glyph: Equatable {
        /// Check arrows — tapping starts a check. No download glyph here: nothing downloads until the
        /// user confirms an available update.
        case check
        /// Indeterminate spinner.
        case spinning
        /// Confirm mark — an update is available and waits for the user to start the download.
        case confirm
        /// Down arrow inside a progress ring (`0...1`, `nil` while the total size is unknown).
        case downloading(Double?)
        /// Relaunch mark — the update is extracted and waits for the restart confirmation.
        case relaunch
    }

    public let glyph: Glyph
    /// `false` while the icon must not respond to taps (check, download, installation in flight).
    public let isEnabled: Bool

    public init(glyph: Glyph, isEnabled: Bool) {
        self.glyph = glyph
        self.isEnabled = isEnabled
    }
}

/// The one-click update icon shared by Settings → General → Updates and the status bar menu (HUBO-71).
public struct UpdateFlowIcon: View {
    public enum Size: CGFloat {
        /// 20 pt — settings rows.
        case compact = 20
        /// 24 pt — the status bar menu.
        case regular = 24
    }

    private let state: UpdateIconState
    private let label: String
    private let size: Size
    private let action: () -> Void

    public init(state: UpdateIconState, label: String, size: Size = .compact, action: @escaping () -> Void) {
        self.state = state
        self.label = label
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                ring
                glyph
            }
            .frame(width: size.rawValue, height: size.rawValue)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!state.isEnabled)
        .accessibilityLabel(Text(verbatim: label))
        .help(label)
    }

    @ViewBuilder private var ring: some View {
        let track = DS.Palette.statusNeutral.opacity(0.25)
        if case .downloading(let progress) = state.glyph {
            ZStack {
                Circle().strokeBorder(track, lineWidth: 2)
                if let progress {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(DS.Palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
        } else {
            Circle().strokeBorder(track, lineWidth: 2)
        }
    }

    @ViewBuilder private var glyph: some View {
        switch state.glyph {
        case .check:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: size.rawValue - 4, weight: .medium))
                .foregroundStyle(DS.Palette.accent)
        case .spinning:
            ProgressView()
                .controlSize(.small)
                .tint(DS.Palette.accent)
        case .confirm:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: size.rawValue, weight: .regular))
                .foregroundStyle(DS.Palette.statusOK)
        case .downloading:
            Image(systemName: "arrow.down")
                .font(.system(size: size.rawValue - 8, weight: .semibold))
                .foregroundStyle(DS.Palette.accent)
        case .relaunch:
            Image(systemName: "arrow.counterclockwise.circle.fill")
                .font(.system(size: size.rawValue, weight: .regular))
                .foregroundStyle(DS.Palette.statusOK)
        }
    }
}
