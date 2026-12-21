import SwiftUI

struct ChapterPreferencesView: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: ChapterPreferences
    let chapters: [SourceChapter]
    let save: (ChapterPreferences) -> Void

    private var available: [String] {
        var seen = Set(draft.preferredGroups.map(ChapterPreferences.normalized))
        return chapters.flatMap { $0.scanlators ?? [] }.filter {
            let key = ChapterPreferences.normalized($0)
            return !key.isEmpty && seen.insert(key).inserted
        }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Hide duplicate chapters", isOn: $draft.hideDuplicates)
                } footer: {
                    Text("Choose one release per chapter number, volume and language. Turn this off to browse every translation.")
                }
                if draft.hideDuplicates {
                    Section {
                        ForEach(draft.preferredGroups, id: \.self) { group in
                            Text(group)
                        }
                        .onMove { draft.preferredGroups.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { draft.preferredGroups.remove(atOffsets: $0) }
                    } header: {
                        Text("Preferred groups")
                    } footer: {
                        Text("Drag to rank groups. Poyomi picks the first available unlocked translation, then falls back to source order.")
                    }
                    Section("Available groups") {
                        if available.isEmpty {
                            Text(draft.preferredGroups.isEmpty ? "This source lists no groups." : "All groups ranked.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(available, id: \.self) { group in
                            Button { draft.preferredGroups.append(group) } label: {
                                Label(group, systemImage: "plus.circle")
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Chapter options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(draft); dismiss() } }
            }
        }
    }
}
