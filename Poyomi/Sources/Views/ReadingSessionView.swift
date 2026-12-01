import SwiftUI
import UIKit

/// A full-screen, distraction-free reading timer.
struct ReadingSessionView: View {
    let bookID: UUID
    var onSaved: (Bool) -> Void = { _ in }

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var accumulated: TimeInterval = 0
    @State private var runningSince: Date? = Date()
    @State private var breathe = false
    @State private var ending = false
    @State private var endPage = 0
    @State private var confirmDiscard = false

    private var isRunning: Bool { runningSince != nil }

    private func elapsed(at date: Date) -> TimeInterval {
        accumulated + (runningSince.map { date.timeIntervalSince($0) } ?? 0)
    }

    var body: some View {
        if let book = library.book(bookID) {
            content(book)
        }
    }

    private func content(_ book: Book) -> some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            Circle()
                .fill(book.tint.opacity(isRunning ? 0.4 : 0.18))
                .frame(width: 520, height: 520)
                .blur(radius: 120)
                .scaleEffect(breathe ? 1.15 : 0.85)
                .offset(y: -120)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    CircleIconButton(symbol: "xmark") {
                        if elapsed(at: Date()) > 30 { confirmDiscard = true } else { dismiss() }
                    }
                    Spacer()
                    Text("Reading session")
                        .font(Theme.ui(13, .bold))
                        .textCase(.uppercase)
                        .tracking(1.6)
                        .foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Color.clear.frame(width: 42, height: 42)
                }
                .padding(.horizontal, 20)

                Spacer()

                CoverView(book: book, cornerRadius: 12)
                    .frame(width: 150)
                    .shadow(color: book.tint.opacity(0.5), radius: breathe ? 50 : 24, y: 18)
                    .scaleEffect(breathe && isRunning ? 1.02 : 1)

                VStack(spacing: 6) {
                    Text(book.title)
                        .font(Theme.display(22, .bold))
                        .foregroundStyle(Theme.paper)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text("Started on page \(book.currentPage)")
                        .font(Theme.ui(14))
                        .foregroundStyle(Theme.secondaryText)
                }
                .padding(.top, 26)
                .padding(.horizontal, 30)

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = elapsed(at: context.date)
                    Text(Format.clock(seconds))
                        .font(.system(size: 72, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(countsDown: false))
                        .animation(.snappy, value: Int(seconds))
                        .opacity(isRunning ? 1 : 0.55)
                }
                .padding(.top, 28)

                Text(isRunning ? "Breathe in the page. Your phone will stay awake." : "Paused")
                    .font(Theme.ui(14, .medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .contentTransition(.opacity)
                    .padding(.top, 6)

                Spacer()

                HStack(spacing: 28) {
                    Button {
                        Haptics.rigid()
                        withAnimation(Theme.spring) {
                            if let since = runningSince {
                                accumulated += Date().timeIntervalSince(since)
                                runningSince = nil
                            } else {
                                runningSince = Date()
                            }
                        }
                    } label: {
                        Image(systemName: isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(Theme.paper)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 84, height: 84)
                            .glassBackground(Circle(), interactive: true)
                    }
                    .buttonStyle(PressableStyle(scale: 0.88))
                    .accessibilityLabel(isRunning ? "Pause" : "Resume")

                    Button {
                        Haptics.tap()
                        if let since = runningSince {
                            accumulated += Date().timeIntervalSince(since)
                            runningSince = nil
                        }
                        endPage = book.currentPage
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { ending = true }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 84, height: 84)
                            .background(Circle().fill(book.tint.gradient))
                            .shadow(color: book.tint.opacity(0.5), radius: 18, y: 8)
                    }
                    .buttonStyle(PressableStyle(scale: 0.88))
                    .accessibilityLabel("Finish session")
                }
                .padding(.bottom, 40)
            }

            if ending {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { resume() }
                endPanel(book)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            // The breathing glow loops forever, so it's left still when motion is reduced.
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 3.6).repeatForever(autoreverses: true)) { breathe = true }
            }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .confirmationDialog("End without saving?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Session", role: .destructive) { dismiss() }
            Button("Keep Reading", role: .cancel) {}
        }
    }

    private func resume() {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { ending = false }
        runningSince = Date()
    }

    private func endPanel(_ book: Book) -> some View {
        VStack(spacing: 18) {
            Text("Nice session")
                .font(Theme.display(26, .bold))
                .foregroundStyle(Theme.paper)
            Text("\(Format.duration(accumulated)) of reading. Which page did you reach?")
                .font(Theme.ui(15))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)

            HStack(spacing: 18) {
                pageButton("minus", delta: -1, book: book)
                VStack(spacing: 0) {
                    Text("\(endPage)")
                        .font(.system(size: 54, weight: .bold, design: .serif))
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(value: Double(endPage)))
                    Text(endPage > book.currentPage ? "+\(endPage - book.currentPage) pages" : "page")
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(endPage > book.currentPage ? book.tint : Theme.tertiaryText)
                        .contentTransition(.numericText())
                }
                .frame(minWidth: 120)
                pageButton("plus", delta: 1, book: book)
            }

            if let total = book.pageCount, total > 0 {
                Slider(value: Binding(get: { Double(endPage) }, set: { newValue in
                    let rounded = Int(newValue.rounded())
                    if rounded != endPage { endPage = rounded; Haptics.select() }
                }), in: 0...Double(total))
                .tint(book.tint)
            }

            HStack(spacing: 12) {
                Button("Keep reading") { resume() }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Save") {
                    let finished = library.logProgress(book.id, toPage: endPage, duration: max(accumulated, 1))
                    Haptics.success()
                    onSaved(finished)
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle(tint: book.tint))
            }
        }
        .padding(24)
        .background {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(Theme.inkRaised)
                .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(Theme.hairline))
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 10)
    }

    private func pageButton(_ symbol: String, delta: Int, book: Book) -> some View {
        Button {
            Haptics.tap()
            withAnimation(.snappy) { endPage = max(0, min(book.pageCount ?? Int.max, endPage + delta)) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.paper)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: 0.85))
        .buttonRepeatBehavior(.enabled)
    }
}
