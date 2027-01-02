import SwiftUI
import TFDesignSystem

// MARK: - Shared grouped-form primitives for Settings pages

/// Single-line text input row with a left-aligned label and a uniform right-aligned control column.
struct SettingsTextFieldRow<Accessory: View>: View {
    let title: String
    @Binding var text: String
    var monospaced: Bool
    var prompt: String?
    @ViewBuilder let accessory: () -> Accessory

    init(
        _ title: String,
        text: Binding<String>,
        monospaced: Bool = false,
        prompt: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        _text = text
        self.monospaced = monospaced
        self.prompt = prompt
        self.accessory = accessory
    }

    init(
        _ title: String,
        text: Binding<String>,
        monospaced: Bool = false,
        prompt: String? = nil
    ) where Accessory == EmptyView {
        self.init(title, text: text, monospaced: monospaced, prompt: prompt) { EmptyView() }
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: DS.Space.s2) {
                field
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .font(monospaced ? DS.Typography.mono : DS.Typography.body)
                    .accessibilityLabel(title)
                    .frame(maxWidth: .infinity)
                accessory()
            }
            .frame(width: DS.Size.settingsField, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var field: some View {
        if let prompt {
            TextField(title, text: $text, prompt: Text(verbatim: prompt))
        } else {
            TextField(title, text: $text)
        }
    }
}

/// Secret input row aligned to the same `DS.Size.settingsField` control column as `SettingsTextFieldRow`.
struct SettingsSecretRow: View {
    let title: String
    @Binding var text: String
    let showLabel: String
    let hideLabel: String
    let saveLabel: String
    let onSave: () -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: DS.Space.s2) {
                SecretField(title, text: $text, showLabel: showLabel, hideLabel: hideLabel)
                    .labelsHidden()
                Button(saveLabel, action: onSave)
                    .fixedSize()
            }
            .frame(width: DS.Size.settingsField, alignment: .trailing)
        }
    }
}

/// Keeps a form input and its helper note/error inside one atomic grouped-form row with no divider between them.
struct SettingsFieldWithNoteRow<Field: View, Note: View>: View {
    @ViewBuilder let field: () -> Field
    @ViewBuilder let note: () -> Note

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            field()
            note()
        }
    }
}

/// Footer action row: optional leading action, optional inline status text, and trailing primary button(s).
struct SettingsActionRow<Leading: View, Trailing: View>: View {
    let status: String?
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    init(
        status: String? = nil,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.status = status
        self.leading = leading
        self.trailing = trailing
    }

    init(
        status: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) where Leading == EmptyView {
        self.init(status: status, leading: { EmptyView() }, trailing: trailing)
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.s2) {
            leading()
            if let status, !status.isEmpty {
                Text(status)
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }
            Spacer(minLength: DS.Space.s2)
            trailing()
                .fixedSize()
        }
    }
}

/// Simple left-aligned flow layout so variable chips wrap cleanly across lines inside a form row.
struct SettingsWrapLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if lineWidth > 0 && lineWidth + spacing + size.width > maxWidth {
                totalHeight += lineHeight + lineSpacing
                widest = max(widest, lineWidth)
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth = lineWidth == 0 ? size.width : lineWidth + spacing + size.width
                lineHeight = max(lineHeight, size.height)
            }
        }
        totalHeight += lineHeight
        widest = max(widest, lineWidth)
        return CGSize(width: proposal.width ?? widest, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var cursorX = bounds.minX
        var cursorY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > bounds.minX && cursorX + size.width > bounds.maxX {
                cursorX = bounds.minX
                cursorY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: cursorX, y: cursorY), proposal: ProposedViewSize(size))
            cursorX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
