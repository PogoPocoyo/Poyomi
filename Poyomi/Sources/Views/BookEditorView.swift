import PhotosUI
import UIKit
import SwiftUI

struct BookEditorView: View {
    enum Mode {
        case create
        case edit(UUID)
    }

    let mode: Mode
    var onCreated: (UUID) -> Void = { _ in }

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var authors = ""
    @State private var pages = ""
    @State private var currentPage = ""
    @State private var year = ""
    @State private var publisher = ""
    @State private var isbn = ""
    @State private var subjects = ""
    @State private var summary = ""
    @State private var status: ReadingStatus = .wantToRead
    @State private var photoItem: PhotosPickerItem?
    @State private var coverData: Data?
    @State private var coverPreview: UIImage?
    @State private var removeCover = false
    @State private var loaded = false

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingBook: Book? {
        if case .edit(let id) = mode { return library.book(id) }
        return nil
    }

    private var canSave: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    coverPicker
                    VStack(spacing: 12) {
                        EditorField(label: "Title", text: $title, prompt: "Required", serif: true)
                        EditorField(label: "Author", text: $authors, prompt: "Separate several with commas")
                    }
                    if !isEditing {
                        statusChooser
                    }
                    HStack(spacing: 12) {
                        EditorField(label: "Pages", text: $pages, prompt: "—", keyboard: .numberPad)
                        if isEditing {
                            EditorField(label: "Current page", text: $currentPage, prompt: "0", keyboard: .numberPad)
                        }
                        EditorField(label: "Year", text: $year, prompt: "—", keyboard: .numberPad)
                    }
                    VStack(spacing: 12) {
                        EditorField(label: "Publisher", text: $publisher, prompt: "Optional")
                        EditorField(label: "ISBN", text: $isbn, prompt: "Optional", keyboard: .numbersAndPunctuation)
                        EditorField(label: "Subjects", text: $subjects, prompt: "e.g. Fantasy, Poetry")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Description").sectionTitle()
                        TextEditor(text: $summary)
                            .font(.system(size: 16, design: .serif))
                            .foregroundStyle(Theme.paper)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 130)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.inkRaised.ignoresSafeArea())
            .navigationTitle(isEditing ? "Edit Book" : "New Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Save" : "Add") { save() }
                        .fontWeight(.bold)
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: load)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        withAnimation(Theme.spring) {
                            coverData = data
                            coverPreview = image
                            removeCover = false
                        }
                    }
                }
            }
        }
        .presentationCornerRadius(36)
    }

    // MARK: Pieces

    private var coverPicker: some View {
        HStack(spacing: 18) {
            Group {
                if let coverPreview {
                    Image(uiImage: coverPreview).resizable().scaledToFill()
                } else if !removeCover, let book = editingBook, let file = book.coverFile, let image = CoverStore.image(named: file) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    GeneratedCover(title: title.isEmpty ? "Untitled" : title,
                                   author: authors.isEmpty ? "Author" : authors,
                                   hue: Book.stableHue(for: title + authors))
                }
            }
            .frame(width: 100, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { BookSpineSheen().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
            .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
            .animation(.easeInOut(duration: 0.25), value: title)

            VStack(alignment: .leading, spacing: 10) {
                Text("Cover").sectionTitle()
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label(hasCover ? "Replace photo" : "Choose photo", systemImage: "photo.on.rectangle")
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Theme.amber))
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                if hasCover {
                    Button {
                        withAnimation(Theme.spring) {
                            coverPreview = nil
                            coverData = nil
                            photoItem = nil
                            removeCover = true
                        }
                    } label: {
                        Text("Use typographic cover")
                            .font(Theme.ui(13, .medium))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Text("Without a photo, Poyomi designs a cover from the title.")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var hasCover: Bool {
        coverPreview != nil || (!removeCover && editingBook?.coverFile != nil)
    }

    private var statusChooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Status").sectionTitle()
            HStack(spacing: 8) {
                ForEach([ReadingStatus.wantToRead, .reading, .finished]) { option in
                    Button {
                        Haptics.select()
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { status = option }
                    } label: {
                        TagChip(text: option.title, symbol: option.symbol, tint: option.color, filled: status == option)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Load & save

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let book = editingBook else { return }
        title = book.title
        authors = book.authors.joined(separator: ", ")
        pages = book.pageCount.map { String($0) } ?? ""
        currentPage = String(book.currentPage)
        year = book.publishYear.map { String($0) } ?? ""
        publisher = book.publisher ?? ""
        isbn = book.isbn ?? ""
        subjects = book.subjects.joined(separator: ", ")
        summary = book.summary ?? ""
    }

    private func save() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let authorList = authors.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let subjectList = subjects.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let pageCount = Int(pages.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        let cleanISBN = isbn.filter { $0.isNumber || $0 == "X" || $0 == "x" }

        func apply(_ book: inout Book) {
            book.title = cleanTitle
            book.authors = authorList
            book.pageCount = pageCount
            book.publishYear = Int(year.trimmingCharacters(in: .whitespaces))
            book.publisher = publisher.trimmingCharacters(in: .whitespaces).isEmpty ? nil : publisher.trimmingCharacters(in: .whitespaces)
            book.isbn = cleanISBN.isEmpty ? nil : cleanISBN
            book.subjects = subjectList
            book.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch mode {
        case .edit(let id):
            library.update(id) { book in
                apply(&book)
                if let page = Int(currentPage.trimmingCharacters(in: .whitespaces)) {
                    book.currentPage = max(0, min(page, pageCount ?? Int.max))
                }
                if removeCover && coverData == nil {
                    CoverStore.delete(named: book.coverFile)
                    book.coverFile = nil
                    book.coverTint = nil
                }
            }
            if let coverData { library.setCover(coverData, for: id) }
            Haptics.success()
            dismiss()
        case .create:
            var book = Book(title: cleanTitle, authors: authorList, status: .wantToRead)
            apply(&book)
            if let coverData, let saved = CoverStore.save(coverData) {
                book.coverFile = saved.file
                book.coverTint = saved.tint
            }
            library.add(book)
            if status != .wantToRead { library.setStatus(book.id, status) }
            Haptics.success()
            onCreated(book.id)
            dismiss()
        }
    }
}

struct EditorField: View {
    let label: String
    @Binding var text: String
    var prompt: String = ""
    var keyboard: UIKeyboardType = .default
    var serif = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(Theme.ui(11, .bold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(Theme.tertiaryText)
            TextField(prompt, text: $text)
                .keyboardType(keyboard)
                .font(serif ? Theme.display(19, .semibold) : Theme.ui(16, .medium))
                .foregroundStyle(Theme.paper)
                .autocorrectionDisabled(keyboard != .default)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline))
    }
}
