import SwiftUI

/// Downloaded chapters and the page image cache, with ways to reclaim space.
struct StorageView: View {
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var cacheBytes: Int64?
    @State private var clearingCache = false
    @State private var confirmDeleteAll = false
    @State private var deleteAfterReading = ReaderSettings.load().deleteAfterReading

    var body: some View {
        NavigationStack {
            List {
                summary
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))

                Section {
                    if downloads.pendingCount > 0 {
                        HStack(spacing: 12) {
                            if downloads.isOffline {
                                Image(systemName: "wifi.slash").foregroundStyle(Theme.amber)
                            } else if downloads.isWaitingForWifi {
                                Image(systemName: "wifi").foregroundStyle(Theme.amber)
                            } else {
                                ProgressView().tint(Theme.amber)
                            }
                            Text(pendingStatus)
                                .font(Theme.ui(14, .medium))
                                .foregroundStyle(Theme.secondaryText)
                                .contentTransition(.numericText())
                        }
                        .listRowBackground(Color.white.opacity(0.04))
                        Button(role: .destructive) {
                            Haptics.soft()
                            withAnimation(Theme.spring) { downloads.cancelAll() }
                        } label: {
                            Label("Cancel All Downloads", systemImage: "xmark.circle")
                                .font(Theme.ui(15, .semibold))
                                .foregroundStyle(Theme.ember)
                        }
                        .listRowBackground(Color.white.opacity(0.04))
                    }
                    let series = downloads.seriesSummaries
                    if series.isEmpty {
                        Text("No downloaded chapters. Long-press a chapter, or use the download menu on a series, to save it for offline reading.")
                            .font(Theme.ui(14))
                            .foregroundStyle(Theme.secondaryText)
                            .listRowBackground(Color.white.opacity(0.04))
                    }
                    ForEach(series) { item in
                        seriesRow(item)
                            .listRowBackground(Color.white.opacity(0.04))
                            .swipeActions {
                                Button(role: .destructive) { delete(item) } label: { Label("Delete", systemImage: "trash") }
                            }
                            .contextMenu {
                                Button(role: .destructive) { delete(item) } label: { Label("Delete Downloads", systemImage: "trash") }
                            }
                    }
                    if !series.isEmpty {
                        Button(role: .destructive) { confirmDeleteAll = true } label: {
                            Label("Delete All Downloads", systemImage: "trash")
                                .font(Theme.ui(15, .semibold))
                                .foregroundStyle(Theme.ember)
                        }
                        .listRowBackground(Color.white.opacity(0.04))
                    }
                } header: {
                    sectionHeader("Downloads")
                }

                Section {
                    Toggle(isOn: Binding(get: { deleteAfterReading }, set: { setDeleteAfterReading($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Delete chapters after reading").font(Theme.ui(15, .semibold)).foregroundStyle(Theme.paper)
                            Text("Removes a downloaded chapter once you reach its last page")
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                    }
                    .tint(Theme.amber)
                    .listRowBackground(Color.white.opacity(0.04))
                } header: {
                    sectionHeader("Reading")
                }

                Section {
                    Button {
                        Task { await clearCache() }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Clear Image Cache").font(Theme.ui(15, .semibold)).foregroundStyle(Theme.paper)
                                Text("Pages and covers kept from online reading")
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.tertiaryText)
                            }
                            Spacer()
                            if clearingCache || cacheBytes == nil {
                                ProgressView().tint(Theme.secondaryText)
                            } else if let cacheBytes {
                                Text(Format.bytes(cacheBytes))
                                    .font(Theme.ui(13, .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(clearingCache || cacheBytes == 0)
                    .listRowBackground(Color.white.opacity(0.04))
                } header: {
                    sectionHeader("Cache")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.inkRaised.ignoresSafeArea())
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.bold) }
            }
            .task { await measureCache() }
            .confirmationDialog("Delete all downloaded chapters?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete All Downloads", role: .destructive) {
                    Haptics.warning()
                    withAnimation(Theme.spring) { downloads.deleteAll() }
                }
            } message: {
                Text("\(Format.bytes(downloads.totalBytes)) will be freed. Reading progress is kept.")
            }
        }
        .presentationCornerRadius(36)
    }

    private var pendingStatus: String {
        let count = downloads.pendingCount
        if downloads.isOffline { return "\(count) waiting for a connection" }
        if downloads.isWaitingForWifi { return "\(count) waiting for Wi-Fi" }
        return "Downloading \(count) \(count == 1 ? "chapter" : "chapters")"
    }

    private var summary: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Format.bytes(downloads.totalBytes))
                    .font(Theme.display(34, .bold))
                    .foregroundStyle(Theme.paper)
                    .contentTransition(.numericText())
                Text("used by downloads")
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            if let cacheBytes {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Format.bytes(cacheBytes))
                        .font(Theme.display(20, .semibold))
                        .foregroundStyle(Theme.paper.opacity(0.8))
                        .contentTransition(.numericText())
                    Text("image cache")
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
        }
        .animation(Theme.spring, value: downloads.totalBytes)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title).sectionTitle().foregroundStyle(Theme.mist)
    }

    private func seriesRow(_ item: DownloadSeriesSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(1)
                Text("\(item.chapterCount) \(item.chapterCount == 1 ? "chapter" : "chapters")")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.tertiaryText)
            }
            Spacer()
            Text(Format.bytes(item.bytes))
                .font(Theme.ui(13, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.vertical, 4)
    }

    private func delete(_ item: DownloadSeriesSummary) {
        Haptics.soft()
        withAnimation(Theme.spring) { downloads.deleteSeries(sourceKey: item.sourceKey, mangaKey: item.mangaKey) }
    }

    private func setDeleteAfterReading(_ value: Bool) {
        Haptics.select()
        deleteAfterReading = value
        // Reload first so other reader settings changed elsewhere aren't overwritten.
        var settings = ReaderSettings.load()
        settings.deleteAfterReading = value
        settings.save()
    }

    /// Sizing walks every cached file, so it runs off the main thread.
    private func measureCache() async {
        let bytes = await Task.detached(priority: .utility) { SourceImageCache.diskUsage }.value
        withAnimation(Theme.spring) { cacheBytes = bytes }
    }

    private func clearCache() async {
        clearingCache = true
        await Task.detached(priority: .userInitiated) { SourceImageCache.clear() }.value
        clearingCache = false
        Haptics.success()
        await measureCache()
    }
}
