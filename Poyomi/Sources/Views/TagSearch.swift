import SwiftUI

/// The row under a search field: a Tags button that opens the tag picker, then the chosen tags. Tapping a chosen tag
/// removes it.
struct TagBar: View {
    let selection: TagSelection
    var tint: Color = Theme.amber
    var onPick: () -> Void
    var onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button {
                    Haptics.tap()
                    onPick()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selection.isEmpty ? "tag" : "tag.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(selection.isEmpty ? Theme.paper : tint)
                        Text(selection.isEmpty ? "Tags" : "Tags · \(selection.count)")
                            .font(Theme.ui(13, .semibold))
                            .contentTransition(.numericText())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                    .foregroundStyle(Theme.paper)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .glassBackground(Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                .accessibilityLabel(selection.isEmpty ? "Search by tag" : "Tags: \(selection.summary)")
                .accessibilityHint("Opens the tag list")

                ForEach(selection.included, id: \.self) { tag in
                    removable(tag, excluded: false)
                }
                ForEach(selection.excluded, id: \.self) { tag in
                    removable(tag, excluded: true)
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: selection)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func removable(_ tag: String, excluded: Bool) -> some View {
        Button {
            Haptics.select()
            onRemove(tag)
        } label: {
            HStack(spacing: 5) {
                if excluded { Image(systemName: "minus").font(.system(size: 10, weight: .heavy)) }
                Text(tag).font(Theme.ui(13, .semibold)).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).opacity(0.7)
            }
            .tagStyle(excluded ? .excluded : .included, tint: tint)
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .transition(.scale(scale: 0.6).combined(with: .opacity))
        .accessibilityLabel(excluded ? "Not \(tag)" : tag)
        .accessibilityHint("Removes this tag")
    }
}

/// Every tag the searched sources offer, as chips to tap. Tap includes a tag; a tag the sources can leave out has
/// "Leave out" in its context menu. The choice is handed back when the sheet closes.
struct TagPickerSheet: View {
    let options: [TagOption]
    var isLoading = false
    var title = "Search by tag"
    /// Under the title, e.g. which source the tags come from.
    var subtitle: String?
    var tint: Color = Theme.amber
    var onDone: (TagSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var selection: TagSelection
    @State private var filter = ""
    @FocusState private var filterFocused: Bool

    init(options: [TagOption], selection: TagSelection, isLoading: Bool = false, title: String = "Search by tag",
         subtitle: String? = nil, tint: Color = Theme.amber, onDone: @escaping (TagSelection) -> Void) {
        self.options = options
        self.isLoading = isLoading
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.onDone = onDone
        _selection = State(initialValue: selection)
    }

    /// Chosen tags first, then the rest, narrowed by the filter text.
    private var shown: [TagOption] {
        let key = SourceTags.normalize(filter)
        let matching = key.isEmpty ? options : options.filter { $0.id.contains(key) }
        let chosen = matching.filter { selection.state(of: $0.name) != .off }
        return chosen + matching.filter { selection.state(of: $0.name) == .off }
    }

    private var anyExcludable: Bool { options.contains(where: \.canExclude) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Theme.display(26, .heavy))
                        .foregroundStyle(Theme.paper)
                    Text(subtitle ?? (anyExcludable ? "Tap to include. Hold a tag to leave it out." : "Tap the tags a title must have."))
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 8)
                if !selection.isEmpty {
                    Button("Clear") {
                        Haptics.tap()
                        withAnimation(reduceMotion ? Theme.fade : Theme.spring) { selection = TagSelection() }
                    }
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(tint)
                    .frame(minWidth: 44, minHeight: 44)
                    .transition(.opacity)
                }
                CircleIconButton(symbol: "checkmark", size: 44) { dismiss() }
                    .accessibilityLabel("Done")
            }

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiaryText)
                TextField("Find a tag", text: $filter)
                    .font(Theme.ui(16))
                    .foregroundStyle(Theme.paper)
                    .focused($filterFocused)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !filter.isEmpty {
                    Button { withAnimation(.snappy) { filter = "" } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, filter.isEmpty ? 16 : 4)
            .frame(height: 48)
            .glassBackground(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))

            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .animation(reduceMotion ? Theme.fade : Theme.spring, value: selection)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(36)
        .presentationBackground(Theme.ink)
        .onDisappear { onDone(selection) }
    }

    @ViewBuilder
    private var content: some View {
        if options.isEmpty {
            VStack(spacing: 12) {
                if isLoading {
                    ProgressView().tint(tint)
                    Text("Gathering tags from your sources…")
                } else {
                    Image(systemName: "tag.slash")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.tertiaryText)
                    Text("None of these sources let you search by tag.")
                        .multilineTextAlignment(.center)
                }
            }
            .font(Theme.ui(14))
            .foregroundStyle(Theme.secondaryText)
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        } else if shown.isEmpty {
            Text("No tag called “\(filter)”.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
                .padding(.top, 12)
        } else {
            FlowLayout(spacing: 8) {
                ForEach(shown) { option in
                    chip(option)
                }
            }
        }
    }

    private func chip(_ option: TagOption) -> some View {
        let state = selection.state(of: option.name)
        return Button {
            Haptics.select()
            selection.toggle(option.name)
        } label: {
            HStack(spacing: 5) {
                switch state {
                case .included: Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
                case .excluded: Image(systemName: "minus").font(.system(size: 10, weight: .heavy))
                case .off: EmptyView()
                }
                Text(option.name).font(Theme.ui(14, .medium)).lineLimit(1)
            }
            .tagStyle(state == .included ? .included : state == .excluded ? .excluded : .off, tint: tint)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .contextMenu {
            if state != .included {
                Button { selection.remove(option.name); selection.toggle(option.name) } label: {
                    Label("Include", systemImage: "checkmark")
                }
            }
            if option.canExclude && state != .excluded {
                Button { selection.exclude(option.name) } label: { Label("Leave out", systemImage: "minus.circle") }
            }
            if state != .off {
                Button { selection.remove(option.name) } label: { Label("Remove", systemImage: "xmark") }
            }
        }
        .accessibilityLabel(option.name)
        .accessibilityValue(state == .included ? "Included" : state == .excluded ? "Left out" : "")
        .accessibilityAddTraits(state == .off ? [] : .isSelected)
    }
}

enum TagChipState { case off, included, excluded }

extension View {
    /// The capsule of a tag chip: filled with the tint when included, ember outline when left out, faint otherwise.
    func tagStyle(_ state: TagChipState, tint: Color) -> some View {
        let fill: Color = switch state {
        case .included: tint
        case .excluded: Theme.ember.opacity(0.14)
        case .off: Color.white.opacity(0.06)
        }
        let text: Color = switch state {
        case .included: Theme.ink
        case .excluded: Theme.ember
        case .off: Theme.paper
        }
        let stroke: Color = switch state {
        case .included: .clear
        case .excluded: Theme.ember.opacity(0.45)
        case .off: Theme.hairline
        }
        return self
            .foregroundStyle(text)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(stroke))
    }
}
