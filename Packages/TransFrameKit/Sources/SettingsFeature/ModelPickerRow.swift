import SwiftUI
import TFDesignSystem
import TFLocalization

enum ModelPickerOption: Equatable, Hashable, Sendable {
    case useDefault
    case model(String)
    case custom(String)
}

struct ModelPickerMatchResult: Equatable, Sendable {
    let trimmedQuery: String
    let isUsingSuggested: Bool
    let showsDefaultOption: Bool
    let customCurrentModel: String?
    let filteredModels: [String]
    let customOption: String?
    private let currentTrimmed: String
    private let hasDefaultOption: Bool

    init(
        trimmedQuery: String, isUsingSuggested: Bool, showsDefaultOption: Bool, customCurrentModel: String?,
        filteredModels: [String], customOption: String?, currentTrimmed: String, hasDefaultOption: Bool
    ) {
        self.trimmedQuery = trimmedQuery
        self.isUsingSuggested = isUsingSuggested
        self.showsDefaultOption = showsDefaultOption
        self.customCurrentModel = customCurrentModel
        self.filteredModels = filteredModels
        self.customOption = customOption
        self.currentTrimmed = currentTrimmed
        self.hasDefaultOption = hasDefaultOption
    }

    var listOptions: [ModelPickerOption] {
        var options: [ModelPickerOption] = []
        if showsDefaultOption { options.append(.useDefault) }
        options.append(contentsOf: filteredModels.map { .model($0) })
        return options
    }

    var navigableOptions: [ModelPickerOption] {
        var options = listOptions
        if let customOption { options.append(.custom(customOption)) }
        return options
    }

    var initialHighlight: ModelPickerOption? {
        if !trimmedQuery.isEmpty {
            if let first = filteredModels.first { return .model(first) }
            if let customOption { return .custom(customOption) }
            if showsDefaultOption { return .useDefault }
            return nil
        }
        if hasDefaultOption && currentTrimmed.isEmpty && showsDefaultOption {
            return .useDefault
        }
        if !currentTrimmed.isEmpty && filteredModels.contains(currentTrimmed) {
            return .model(currentTrimmed)
        }
        return navigableOptions.first
    }
}

enum ModelPickerMatcher {
    static func evaluate(
        currentSelection: String, remoteModels: [String]?, suggestedModels: [String],
        defaultModel: String?, defaultLabel: String = "", query: String
    ) -> ModelPickerMatchResult {
        let cleanedRemote = uniqueTrimmed(remoteModels ?? [])
        let cleanedSuggested = uniqueTrimmed(suggestedModels)
        let isUsingSuggested: Bool
        var baseCandidates: [String]
        if !cleanedRemote.isEmpty {
            baseCandidates = cleanedRemote
            isUsingSuggested = false
        } else {
            baseCandidates = cleanedSuggested
            isUsingSuggested = !cleanedSuggested.isEmpty
        }

        let currentTrimmed = currentSelection.trimmingCharacters(in: .whitespacesAndNewlines)
        let customCurrentModel: String?
        if !currentTrimmed.isEmpty && !baseCandidates.contains(currentTrimmed) {
            customCurrentModel = currentTrimmed
            baseCandidates.insert(currentTrimmed, at: 0)
        } else {
            customCurrentModel = nil
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let hasDefaultOption = defaultModel != nil

        let showsDefaultOption: Bool
        let filteredModels: [String]
        let customOption: String?
        if tokens.isEmpty {
            showsDefaultOption = hasDefaultOption
            filteredModels = baseCandidates
            customOption = nil
        } else {
            let defaultText = defaultModel ?? ""
            showsDefaultOption = hasDefaultOption && tokens.allSatisfy { token in
                defaultLabel.localizedCaseInsensitiveContains(token) || defaultText.localizedCaseInsensitiveContains(token)
            }
            filteredModels = rankedMatches(in: baseCandidates, query: trimmedQuery, tokens: tokens)
            customOption = baseCandidates.contains(trimmedQuery) ? nil : trimmedQuery
        }

        return ModelPickerMatchResult(
            trimmedQuery: trimmedQuery, isUsingSuggested: isUsingSuggested, showsDefaultOption: showsDefaultOption,
            customCurrentModel: customCurrentModel, filteredModels: filteredModels, customOption: customOption,
            currentTrimmed: currentTrimmed, hasDefaultOption: hasDefaultOption
        )
    }

    static func value(for option: ModelPickerOption) -> String {
        switch option {
        case .useDefault: ""
        case .model(let name), .custom(let name): name
        }
    }

    private static func uniqueTrimmed(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func rankedMatches(in candidates: [String], query: String, tokens: [String]) -> [String] {
        let lowerQuery = query.lowercased()
        let matched = candidates.enumerated().compactMap { index, candidate -> (rank: Int, index: Int, value: String)? in
            guard tokens.allSatisfy({ candidate.localizedCaseInsensitiveContains($0) }) else { return nil }
            let rank: Int
            if candidate == query {
                rank = 0
            } else if candidate.compare(query, options: .caseInsensitive) == .orderedSame {
                rank = 1
            } else if candidate.lowercased().hasPrefix(lowerQuery) {
                rank = 2
            } else {
                rank = 3
            }
            return (rank, index, candidate)
        }
        return matched.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.index < rhs.index : lhs.rank < rhs.rank
        }.map(\.value)
    }
}

struct ModelPickerConfig: Equatable {
    let title: String
    let selection: String
    let remoteModels: [String]?
    let suggestedModels: [String]
    let defaultModel: String?
    let isLoading: Bool
    let statusMessage: String?
}

struct SettingsModelPickerRow: View {
    let config: ModelPickerConfig
    let onSelect: (String) -> Void
    let onOpen: () -> Void
    let onRefresh: () -> Void

    @Environment(Localizer.self) private var l10n
    @State private var isPopoverPresented = false
    @State private var isHoveringTrigger = false

    private var trimmedSelection: String {
        config.selection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var defaultLabel: String? {
        guard let defaultModel = config.defaultModel else { return nil }
        let trimmed = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? l10n[.privacyModelOverrideClear] : l10n.string(.enginesModelUseDefault, trimmed)
    }

    var body: some View {
        SettingsFieldWithNoteRow {
            LabeledContent(config.title) {
                HStack(spacing: DS.Space.s2) {
                    triggerButton
                    refreshControl
                    if config.defaultModel != nil && !trimmedSelection.isEmpty {
                        IconButton(l10n[.privacyModelOverrideClear], systemImage: "arrow.counterclockwise") {
                            onSelect("")
                        }
                    }
                }
                .frame(width: DS.Size.settingsField, alignment: .trailing)
            }
        } note: {
            if let message = config.statusMessage, !message.isEmpty {
                Text(message)
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var triggerButton: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            HStack(spacing: DS.Space.s1) {
            if !trimmedSelection.isEmpty {
                Text(verbatim: trimmedSelection).font(DS.Typography.mono).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text(defaultLabel ?? l10n[.enginesModelsChoose]).font(DS.Typography.body).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: DS.Space.s1)
            Image(systemName: "chevron.up.chevron.down").font(DS.Typography.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, DS.Space.s2)
        .frame(maxWidth: .infinity, minHeight: DS.Size.settingsControlHeight, maxHeight: DS.Size.settingsControlHeight)
        .background(
            isHoveringTrigger ? AnyShapeStyle(.quinary) : AnyShapeStyle(DS.Palette.surfaceControl),
            in: .rect(cornerRadius: DS.Radius.control)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.control)
                .strokeBorder(isPopoverPresented ? DS.Palette.accent : DS.Palette.separator, lineWidth: isPopoverPresented ? 1.5 : 0.75)
        )
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .onHover { isHoveringTrigger = $0 }
    .accessibilityLabel(config.title)
    .accessibilityValue(trimmedSelection.isEmpty ? (defaultLabel ?? l10n[.enginesModelsChoose]) : trimmedSelection)
    .onChange(of: isPopoverPresented) { _, presented in if presented { onOpen() } }
    .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
        ModelPickerPopoverContent(
            config: config, defaultLabel: defaultLabel,
            onSelect: { onSelect($0); isPopoverPresented = false },
            onRefresh: onRefresh, onClose: { isPopoverPresented = false }
        )
    }
    }

    @ViewBuilder
    private var refreshControl: some View {
        if config.isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
        } else {
            IconButton(l10n[.enginesFetchModelsAction], systemImage: "arrow.clockwise", action: onRefresh)
        }
    }
}

struct ModelPickerPopoverContent: View {
    let config: ModelPickerConfig
    let defaultLabel: String?
    let onSelect: (String) -> Void
    let onRefresh: () -> Void
    let onClose: () -> Void

    @Environment(Localizer.self) private var l10n
    @FocusState private var isSearchFocused: Bool
    @State private var query: String
    @State private var highlightedOption: ModelPickerOption?

    init(
        config: ModelPickerConfig, defaultLabel: String?, initialQuery: String = "",
        onSelect: @escaping (String) -> Void, onRefresh: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        self.config = config
        self.defaultLabel = defaultLabel
        self.onSelect = onSelect
        self.onRefresh = onRefresh
        self.onClose = onClose
        _query = State(initialValue: initialQuery)
    }

    private var trimmedSelection: String {
        config.selection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchResult: ModelPickerMatchResult {
        ModelPickerMatcher.evaluate(
            currentSelection: config.selection, remoteModels: config.remoteModels, suggestedModels: config.suggestedModels,
            defaultModel: config.defaultModel, defaultLabel: defaultLabel ?? "", query: query
        )
    }

    private var failureDetail: String? {
        guard config.remoteModels?.isEmpty ?? true,
              let message = config.statusMessage,
              !message.isEmpty,
              message != l10n[.enginesModelsEmpty] else {
            return nil
        }
        return message
    }

    var body: some View {
        let result = matchResult
        VStack(alignment: .leading, spacing: 0) {
            searchBar(result: result)
            Divider()
            sourceHeader
            if let failureDetail {
                Text(failureDetail)
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, DS.Space.s3)
                    .padding(.bottom, DS.Space.s1)
            }
            Divider()
            optionsList(result: result)
            if let custom = result.customOption { Divider(); customOptionFooter(custom) }
        }
        .frame(width: DS.Size.settingsModelPopoverWidth)
        .onAppear {
            highlightedOption = result.initialHighlight
            Task { @MainActor in await Task.yield(); isSearchFocused = true }
        }
        .onChange(of: query) { _, _ in highlightedOption = matchResult.initialHighlight }
        .onChange(of: config.remoteModels) { _, _ in syncHighlightIfNeeded() }
        .onChange(of: config.selection) { _, _ in syncHighlightIfNeeded() }
        .onKeyPress(.escape) { onClose(); return .handled }
    }

    private func searchBar(result: ModelPickerMatchResult) -> some View {
        HStack(spacing: DS.Space.s2) {
            Image(systemName: "magnifyingglass").font(DS.Typography.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(l10n[.enginesModelSearchPlaceholder], text: $query, prompt: Text(l10n[.enginesModelSearchPlaceholder]))
                .labelsHidden().textFieldStyle(.plain)
                .font(query.isEmpty ? DS.Typography.secondary : DS.Typography.mono)
                .multilineTextAlignment(.leading)
                .focused($isSearchFocused).accessibilityLabel(l10n[.enginesModelSearchPlaceholder])
                .onSubmit { commitHighlighted(result: result) }
                .onKeyPress(.downArrow) { moveHighlight(by: 1, in: result.navigableOptions); return .handled }
                .onKeyPress(.upArrow) { moveHighlight(by: -1, in: result.navigableOptions); return .handled }
            if !query.isEmpty {
                Button { query = ""; isSearchFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n[.historyClearSearch])
            }
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
    }

    private var sourceHeader: some View {
        HStack(spacing: DS.Space.s2) {
            if config.isLoading {
                ProgressView().controlSize(.mini)
                Text(l10n[.enginesModelsLoading]).font(DS.Typography.caption).foregroundStyle(.secondary)
            } else if let remote = config.remoteModels, !remote.isEmpty {
                Text(verbatim: "\(l10n[.enginesFetchModels]) · \(l10n.string(.enginesModelsLoaded, remote.count))")
                    .font(DS.Typography.caption).foregroundStyle(.secondary)
            } else if config.remoteModels != nil {
                Text(l10n[.enginesModelsEmpty]).font(DS.Typography.caption).foregroundStyle(.secondary)
            } else if matchResult.isUsingSuggested {
                Text(l10n[.enginesModelsSuggested]).font(DS.Typography.caption).foregroundStyle(.secondary)
            } else {
                Text(l10n[.enginesFetchModels]).font(DS.Typography.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: DS.Space.s1)
            IconButton(l10n[.enginesFetchModelsAction], systemImage: "arrow.clockwise", action: onRefresh)
                .controlSize(.small).disabled(config.isLoading)
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s1)
    }

    private func optionsList(result: ModelPickerMatchResult) -> some View {
        let rows = result.listOptions
        let rowCount = max(rows.count, 1)
        let listHeight = min(
            CGFloat(rowCount) * DS.Size.settingsModelPopoverRowHeight + DS.Space.s2,
            DS.Size.settingsModelPopoverMaxHeight
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        emptyListState(result: result)
                    } else {
                        ForEach(rows, id: \.self) { option in
                            optionRow(option, result: result)
                                .id(option)
                        }
                    }
                }
                .padding(.vertical, DS.Space.s1)
            }
            .frame(height: listHeight)
            .onChange(of: highlightedOption) { _, next in
                guard let next, rows.contains(next) else { return }
                proxy.scrollTo(next, anchor: .center)
            }
        }
    }

    @ViewBuilder
    private func emptyListState(result: ModelPickerMatchResult) -> some View {
        let message: String = {
            if !result.trimmedQuery.isEmpty { return l10n[.enginesModelsNoMatch] }
            if config.isLoading { return l10n[.enginesModelsLoading] }
            return l10n[.enginesModelsTypeOrFetch]
        }()
        Text(message)
            .font(DS.Typography.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optionRow(_ option: ModelPickerOption, result: ModelPickerMatchResult) -> some View {
        let isHighlighted = highlightedOption == option
        let isSelected: Bool = {
            switch option {
            case .useDefault: trimmedSelection.isEmpty
            case .model(let name), .custom(let name): name == trimmedSelection
            }
        }()
        return Button {
            onSelect(ModelPickerMatcher.value(for: option))
        } label: {
            HStack(spacing: DS.Space.s2) {
                Image(systemName: "checkmark")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Palette.accent)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: DS.Size.settingsStatusIcon)
                    .accessibilityHidden(true)
                switch option {
                case .useDefault:
                    Text(defaultLabel ?? l10n[.privacyModelOverrideClear])
                        .font(DS.Typography.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                case .model(let name), .custom(let name):
                    Text(verbatim: name)
                        .font(DS.Typography.mono)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if name == result.customCurrentModel {
                        Spacer(minLength: DS.Space.s1)
                        Text(l10n[.enginesPresetCustom])
                            .font(DS.Typography.micro)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, DS.Space.s1)
                            .background(.quinary, in: Capsule())
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.s2)
            .frame(maxWidth: .infinity, minHeight: DS.Size.settingsModelPopoverRowHeight, alignment: .leading)
            .background(isHighlighted ? DS.Palette.accent.opacity(0.16) : .clear, in: .rect(cornerRadius: DS.Radius.s))
            .padding(.horizontal, DS.Space.s1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in if hovering { highlightedOption = option } }
    }

    private func customOptionFooter(_ custom: String) -> some View {
        let option = ModelPickerOption.custom(custom)
        let isHighlighted = highlightedOption == option
        return Button {
            onSelect(custom)
        } label: {
            HStack(spacing: DS.Space.s2) {
                Image(systemName: "plus.circle.fill")
                    .font(DS.Typography.body)
                    .foregroundStyle(DS.Palette.accent)
                    .accessibilityHidden(true)
                Text(l10n.string(.enginesModelUseCustom, custom))
                    .font(DS.Typography.secondary)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
            .frame(maxWidth: .infinity, minHeight: DS.Size.settingsModelPopoverRowHeight, alignment: .leading)
            .background(isHighlighted ? DS.Palette.accent.opacity(0.16) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in if hovering { highlightedOption = option } }
    }

    private func syncHighlightIfNeeded() {
        let result = matchResult
        if let current = highlightedOption, result.navigableOptions.contains(current) { return }
        highlightedOption = result.initialHighlight
    }

    private func moveHighlight(by delta: Int, in options: [ModelPickerOption]) {
        guard !options.isEmpty else {
            highlightedOption = nil
            return
        }
        guard let current = highlightedOption, let index = options.firstIndex(of: current) else {
            highlightedOption = delta >= 0 ? options.first : options.last
            return
        }
        let target = max(0, min(options.count - 1, index + delta))
        highlightedOption = options[target]
    }

    private func commitHighlighted(result: ModelPickerMatchResult) {
        if let current = highlightedOption, result.navigableOptions.contains(current) {
            onSelect(ModelPickerMatcher.value(for: current))
            return
        }
        if let initial = result.initialHighlight {
            onSelect(ModelPickerMatcher.value(for: initial))
        }
    }
}
