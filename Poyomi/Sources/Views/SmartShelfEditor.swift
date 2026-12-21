import SwiftUI

struct SmartShelfEditor: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var shelf: Shelf
    let onSave: (Shelf) -> Void

    private var name: String { shelf.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Shelf name") {
                    TextField("Ready to binge", text: $shelf.name)
                }
                if let rule = Binding($shelf.rule) {
                    Section {
                        Picker("Status", selection: rule.status) {
                            Text("Any").tag(ReadingStatus?.none)
                            ForEach(ReadingStatus.allCases) { status in
                                Text(status.title).tag(Optional(status))
                            }
                        }
                        Toggle("Favourites only", isOn: rule.favouritesOnly)
                        TextField("Tag or genre", text: rule.tag)
                        threshold("Minimum rating", rule.minimumRating, 1...5, 4)
                        threshold("Unread at least", rule.minimumUnread, 0...99999, 20)
                        threshold("Unread at most", rule.maximumUnread, 0...99999, 10)
                        threshold("Days inactive", rule.inactiveDays, 1...36500, 30)
                    } header: {
                        Text("Match all rules")
                    } footer: {
                        if rule.wrappedValue.valid {
                            Text("\(library.books(on: shelf).count) matching titles. Membership updates automatically.")
                        } else {
                            Text("Choose a rule and check that the unread range is valid.")
                        }
                    }
                }
            }
            .navigationTitle("Smart Shelf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        shelf.name = name
                        onSave(shelf)
                        dismiss()
                    }
                    .disabled(name.isEmpty || shelf.rule?.valid != true)
                }
            }
        }
    }

    private func threshold(_ label: String, _ value: Binding<Int?>, _ range: ClosedRange<Int>, _ initial: Int) -> some View {
        VStack {
            Toggle(label, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? initial : nil }))
            if value.wrappedValue != nil {
                let number = Binding<Int>(get: { value.wrappedValue ?? initial },
                                          set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
                Stepper(value: number, in: range) {
                    TextField(label, value: number, format: .number.grouping(.never)).keyboardType(.numberPad)
                }
            }
        }
    }
}
