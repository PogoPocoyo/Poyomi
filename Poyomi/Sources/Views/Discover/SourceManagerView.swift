import SwiftUI

struct SourceManagerView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case installed = "Installed", browse = "Browse", repositories = "Repositories"
        var id: String { rawValue }
    }

    @Environment(SourceManager.self) private var sources
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var section: Pane = .browse
    @State private var query = ""
    @State private var language = Locale.current.language.languageCode?.identifier ?? "en"
    @State private var newRepository = ""
    @State private var errorMessage: String?
    /// A source being removed that has downloaded chapters, waiting for the user to choose what happens to them.
    @State private var sourceToRemove: InstalledSource?
    /// The installed source whose settings screen is open.
    @State private var settingsSource: InstalledSource?
    @State private var updatingAll = false
    @Namespace private var tabs

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                picker
                    .padding(.horizontal, 20)
                Group {
                    switch section {
                    case .installed: installedList
                    case .browse: browseList
                    case .repositories: repositoryList
                    }
                }
                .transition(.opacity.combined(with: .offset(y: 10)))
            }
            .padding(.top, 6)
            .background(Theme.inkRaised.ignoresSafeArea())
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.bold) }
            }
            .task {
                if sources.catalog.isEmpty { await sources.refreshCatalog() }
                if sources.installed.isEmpty == false && section == .browse && sources.catalog.isEmpty { section = .installed }
            }
            .navigationDestination(item: $settingsSource) { source in
                SourceSettingsView(source: source)
            }
            .alert("Source", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
            .confirmationDialog(removeTitle, isPresented: Binding(get: { sourceToRemove != nil }, set: { if !$0 { sourceToRemove = nil } }),
                                titleVisibility: .visible, presenting: sourceToRemove) { source in
                Button("Delete Downloads", role: .destructive) { remove(source, deletingDownloads: true) }
                Button("Keep Downloads") { remove(source, deletingDownloads: false) }
                Button("Cancel", role: .cancel) {}
            } message: { source in
                Text("Deleting frees \(Format.bytes(downloads.usage(sourceKey: source.key).bytes)). Kept chapters can be read again after reinstalling \(source.name).")
            }
        }
        .presentationCornerRadius(36)
    }

    private var picker: some View {
        HStack(spacing: 4) {
            ForEach(Pane.allCases) { item in
                let selected = section == item
                Button {
                    Haptics.select()
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { section = item }
                } label: {
                    Text(item.rawValue)
                        .font(Theme.ui(14, .bold))
                        .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if selected { Capsule().fill(Theme.amber).matchedGeometryEffect(id: "tab", in: tabs) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glassBackground(Capsule())
    }

    // MARK: Installed

    private var installedList: some View {
        List {
            if sources.installed.isEmpty {
                Text("No sources yet. Install some from Browse.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .listRowBackground(Color.clear)
            }
            if !sources.availableUpdates.isEmpty {
                updateAllRow
                    .listRowBackground(Color.white.opacity(0.04))
            }
            ForEach(sources.installed) { source in
                HStack(spacing: 12) {
                    SourceIcon(url: source.iconURL, name: source.name, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name).font(Theme.ui(16, .semibold)).foregroundStyle(Theme.paper)
                        Text("\(source.languageLabel) · v\(source.version)").font(Theme.ui(12)).foregroundStyle(Theme.tertiaryText)
                    }
                    Spacer()
                    if let update = sources.update(for: source) {
                        installButton(update, title: "Update")
                    } else if sources.selectedSource?.key == source.key {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.sage)
                    }
                    Button {
                        Haptics.tap()
                        settingsSource = source
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    // Borderless, so tapping the gear doesn't also select the row.
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(source.name) settings")
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.select()
                    sources.select(source)
                    dismiss()
                }
                .listRowBackground(Color.white.opacity(0.04))
                .swipeActions {
                    Button(role: .destructive) { requestRemove(source) } label: { Label("Remove", systemImage: "trash") }
                }
                .contextMenu {
                    Button { settingsSource = source } label: { Label("Settings", systemImage: "gearshape") }
                    Button(role: .destructive) { requestRemove(source) } label: { Label("Remove", systemImage: "trash") }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var updateAllRow: some View {
        let count = sources.availableUpdates.count
        return HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Theme.amber.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) \(count == 1 ? "update" : "updates") available").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.paper)
                Text("Updates often fix sources that stopped working").font(Theme.ui(12)).foregroundStyle(Theme.tertiaryText)
            }
            Spacer()
            Button {
                Haptics.tap()
                updatingAll = true
                Task {
                    let failed = await sources.updateAll()
                    updatingAll = false
                    if failed.isEmpty {
                        Haptics.success()
                    } else {
                        Haptics.warning()
                        errorMessage = "Couldn't update \(failed.joined(separator: ", "))."
                    }
                }
            } label: {
                ZStack {
                    if updatingAll { ProgressView().tint(Theme.ink) } else { Text("Update All").font(Theme.ui(13, .bold)) }
                }
                .foregroundStyle(Theme.ink)
                .frame(width: 92, height: 30)
                .background(Capsule().fill(Theme.amber))
            }
            .buttonStyle(.borderless)
            .disabled(updatingAll)
        }
    }

    private var removeTitle: String {
        let count = sourceToRemove.map { downloads.usage(sourceKey: $0.key).chapters } ?? 0
        return "Delete \(count) downloaded \(count == 1 ? "chapter" : "chapters") too?"
    }

    /// Asks about downloaded chapters first, if the source has any.
    private func requestRemove(_ source: InstalledSource) {
        if downloads.usage(sourceKey: source.key).chapters > 0 {
            sourceToRemove = source
        } else {
            remove(source, deletingDownloads: false)
        }
    }

    private func remove(_ source: InstalledSource, deletingDownloads: Bool) {
        Haptics.soft()
        // Queued chapters can't download without the source, so they're cancelled either way.
        if deletingDownloads {
            downloads.deleteSource(sourceKey: source.key)
        } else {
            downloads.cancelDownloads(sourceKey: source.key)
        }
        withAnimation { sources.remove(source) }
    }

    // MARK: Browse

    private var languages: [String] {
        Array(Set(sources.catalog.flatMap(\.languages))).sorted { lhs, rhs in
            (Locale.current.localizedString(forLanguageCode: lhs) ?? lhs) < (Locale.current.localizedString(forLanguageCode: rhs) ?? rhs)
        }
    }

    private var filteredCatalog: [AvailableSource] {
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        return sources.catalog.filter { source in
            (sources.showAdultSources || !source.isAdult)
                && (language == "all" || source.languages.contains(language) || source.languages.contains("multi"))
                && (trimmed.isEmpty || source.name.lowercased().contains(trimmed) || (source.baseURL?.lowercased().contains(trimmed) ?? false))
        }
    }

    private var browseList: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiaryText)
                    TextField("Search sources", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                Menu {
                    Picker("Language", selection: $language) {
                        Text("All languages").tag("all")
                        ForEach(languages, id: \.self) { code in
                            Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
                        }
                    }
                    Toggle("Show 18+ sources", isOn: Binding(get: { sources.showAdultSources }, set: { sources.setShowAdultSources($0) }))
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.amber)
                }
            }
            .padding(.horizontal, 20)

            switch sources.catalogState {
            case .loading where sources.catalog.isEmpty:
                Spacer()
                ProgressView("Loading repositories…").tint(Theme.amber).foregroundStyle(Theme.secondaryText)
                Spacer()
            case .failed(let message) where sources.catalog.isEmpty:
                Spacer()
                VStack(spacing: 12) {
                    Text(message).font(Theme.ui(14)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    Button("Retry") { Task { await sources.refreshCatalog() } }.buttonStyle(SecondaryButtonStyle()).frame(width: 160)
                }
                .padding(30)
                Spacer()
            default:
                List {
                    Text("\(filteredCatalog.count) sources")
                        .font(Theme.ui(12, .semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .listRowBackground(Color.clear)
                    ForEach(filteredCatalog) { source in
                        HStack(spacing: 12) {
                            SourceIcon(url: source.iconURL, name: source.name, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(source.name).font(Theme.ui(16, .semibold)).foregroundStyle(Theme.paper)
                                    if source.isAdult {
                                        Text("18+").font(Theme.ui(10, .bold)).foregroundStyle(Theme.ember)
                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                            .background(Capsule().strokeBorder(Theme.ember))
                                    }
                                }
                                Text("\(source.languageLabel) · v\(source.version) · \(sources.repositoryNames[source.repository] ?? "")")
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.tertiaryText)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let installed = sources.source(source.key), installed.version >= source.version {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.sage)
                                    .transition(.scale.combined(with: .opacity))
                            } else {
                                installButton(source, title: sources.source(source.key) == nil ? "Get" : "Update")
                            }
                        }
                        .listRowBackground(Color.white.opacity(0.04))
                    }
                }
                .scrollContentBackground(.hidden)
                .refreshable { await sources.refreshCatalog() }
            }
        }
    }

    private func installButton(_ source: AvailableSource, title: String) -> some View {
        Button {
            Haptics.tap()
            Task {
                do {
                    try await sources.install(source)
                    Haptics.success()
                } catch {
                    Haptics.warning()
                    errorMessage = "\(source.name): \(error.localizedDescription)"
                }
            }
        } label: {
            ZStack {
                if sources.installing.contains(source.key) {
                    ProgressView().tint(Theme.ink)
                } else {
                    Text(title).font(Theme.ui(13, .bold))
                }
            }
            .foregroundStyle(Theme.ink)
            .frame(width: 70, height: 30)
            .background(Capsule().fill(Theme.amber))
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .disabled(sources.installing.contains(source.key))
    }

    // MARK: Repositories

    private var repositoryList: some View {
        List {
            Section {
                HStack {
                    TextField("Repository URL", text: $newRepository)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add") {
                        if sources.addRepository(newRepository) {
                            newRepository = ""
                            Haptics.success()
                            Task { await sources.refreshCatalog() }
                        } else {
                            Haptics.warning()
                        }
                    }
                    .fontWeight(.bold)
                    .disabled(newRepository.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .listRowBackground(Color.white.opacity(0.06))
            } footer: {
                Text("Paste the link to an Aidoku repository’s index.min.json. Only add repositories you trust — sources run code from their authors.")
            }
            Section("Repositories") {
                ForEach(sources.repositories, id: \.self) { repository in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(sources.repositoryNames[repository] ?? URL(string: repository)?.host ?? repository)
                            .font(Theme.ui(15, .semibold))
                            .foregroundStyle(Theme.paper)
                        Text(repository).font(Theme.ui(11)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                    }
                    .listRowBackground(Color.white.opacity(0.04))
                    .swipeActions {
                        Button(role: .destructive) { sources.removeRepository(repository) } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}
