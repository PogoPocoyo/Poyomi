import SwiftUI

/// Where you left off in every series you're reading, then every chapter you've finished, newest first.
struct HistoryView: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let queue = LibraryQuery.continueQueue(library.books)
        let days = LibraryQuery.historyByDay(LibraryQuery.history(library.books))
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(eyebrow: "Reading", title: "History")
                if queue.isEmpty && days.isEmpty {
                    empty
                } else {
                    if !queue.isEmpty {
                        continueSection(queue)
                    }
                    ForEach(days, id: \.day) { group in
                        daySection(group.day, items: group.items)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .background(AmbientBackground(tint: Theme.amber))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func continueSection(_ items: [LibraryQuery.ContinueItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue").sectionTitle()
            ForEach(Array(items.prefix(12).enumerated()), id: \.element.id) { index, item in
                NavigationLink(value: Route.book(item.bookID)) {
                    HStack(spacing: 14) {
                        cover(item.bookID, width: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(Theme.display(16, .semibold))
                                .foregroundStyle(Theme.paper)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("Next: \(item.next.displayTitle)")
                                .font(Theme.ui(13, .medium))
                                .foregroundStyle(Theme.amber)
                                .lineLimit(1)
                            Text("\(item.unread) unread")
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Theme.amber))
                    }
                    .card(padding: 12, radius: Theme.Radius.row)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .staggered(index, delayStep: 0.03)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens the series")
            }
        }
    }

    private func daySection(_ day: Date, items: [LibraryQuery.HistoryItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Format.relativeDay(day)).sectionTitle()
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    NavigationLink(value: Route.book(item.bookID)) {
                        HStack(spacing: 12) {
                            cover(item.bookID, width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(Theme.ui(15, .semibold))
                                    .foregroundStyle(Theme.paper)
                                    .lineLimit(1)
                                Text(item.session.chapterTitle ?? "A chapter")
                                    .font(Theme.ui(13))
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(item.session.date.formatted(date: .omitted, time: .shortened))
                                .font(Theme.ui(12, .medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.98))
                    .accessibilityElement(children: .combine)
                    if index < items.count - 1 {
                        Divider().overlay(Theme.hairline)
                    }
                }
            }
            .padding(.horizontal, 14)
            .card(padding: 0, radius: Theme.Radius.row)
        }
    }

    @ViewBuilder
    private func cover(_ bookID: UUID, width: CGFloat) -> some View {
        if let book = library.book(bookID) {
            CoverView(book: book, cornerRadius: 5)
                .frame(width: width)
        } else {
            Color.clear.frame(width: width, height: width * 1.5)
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.amber)
            Text("No history yet")
                .font(Theme.display(20, .semibold))
                .foregroundStyle(Theme.paper)
            Text("Chapters you finish show up here, newest first.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}
