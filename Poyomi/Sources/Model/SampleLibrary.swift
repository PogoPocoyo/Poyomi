import Foundation

/// Made-up series for the `-PoyomiDemo` screenshots. They follow a source that doesn't exist, so the app never
/// offers them to people; covers fall back to the generated artwork.
enum SampleLibrary {
    static let sourceKey = "demo#poyomi"
    static let sourceName = "Demo"

    private struct Seed {
        let title: String
        let author: String
        let viewer: String
        let chapters: Int
        let read: Int
        let status: ReadingStatus
        let seriesStatus: String
        let rating: Int
        let finishedDaysAgo: Int
        let tags: [String]
        let summary: String
        let shelf: Int?
    }

    private static let seeds: [Seed] = [
        Seed(title: "Lanterns Over Kiyosato", author: "Aoi Minase", viewer: "RightToLeft", chapters: 64, read: 41,
             status: .reading, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Slice of Life", "Mystery"],
             summary: "A night-market lantern maker repairs lamps that remember the people who lit them.", shelf: 0),
        Seed(title: "The Tidewalker's Apprentice", author: "Seo Hana", viewer: "Webtoon", chapters: 132, read: 87,
             status: .reading, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Fantasy", "Adventure", "Full Color"],
             summary: "A girl who can walk on the sea at low tide signs on with a cartographer charting drowned cities.", shelf: 0),
        Seed(title: "Ninth Floor Café", author: "Lin Qiao", viewer: "Webtoon", chapters: 48, read: 12,
             status: .reading, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Romance", "Comedy", "Manhua"],
             summary: "A café that only opens on a floor the building doesn't have serves one regular a week.", shelf: 1),
        Seed(title: "Paper Crane Protocol", author: "Ren Kurosawa", viewer: "RightToLeft", chapters: 96, read: 96,
             status: .finished, seriesStatus: "Completed", rating: 5, finishedDaysAgo: 16, tags: ["Sci-Fi", "Thriller"],
             summary: "A hacker hides messages in origami, and someone in the city has started folding back.", shelf: 0),
        Seed(title: "Winter Orchard", author: "Han Yeorum", viewer: "Webtoon", chapters: 70, read: 70,
             status: .finished, seriesStatus: "Completed", rating: 4, finishedDaysAgo: 58, tags: ["Drama", "Historical"],
             summary: "Two rival families share an orchard that only blooms in the coldest month.", shelf: 1),
        Seed(title: "Star Ferry Delivery", author: "Mei Tanabe", viewer: "RightToLeft", chapters: 38, read: 38,
             status: .finished, seriesStatus: "Completed", rating: 5, finishedDaysAgo: 130, tags: ["Comedy", "Space"],
             summary: "A courier with a rusty ferry promises next-day delivery anywhere in the solar system.", shelf: nil),
        Seed(title: "Ashen Crown", author: "Gu Yan", viewer: "Webtoon", chapters: 210, read: 35,
             status: .abandoned, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Action", "Cultivation"],
             summary: "A disgraced heir climbs a mountain of ash to reclaim a throne nobody else wants.", shelf: nil),
        Seed(title: "Moth & Moonbeam", author: "Iori Sato", viewer: "RightToLeft", chapters: 22, read: 0,
             status: .wantToRead, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Fantasy", "Romance"],
             summary: "A moth spirit falls for the lighthouse keeper whose lamp keeps drawing her in.", shelf: 1),
        Seed(title: "Signal Lost in Busan", author: "Park Jiwoo", viewer: "Webtoon", chapters: 57, read: 0,
             status: .wantToRead, seriesStatus: "Ongoing", rating: 0, finishedDaysAgo: 0, tags: ["Thriller", "Mystery"],
             summary: "A radio host receives calls from listeners who went missing ten years ago.", shelf: nil),
    ]

    static func make() -> (books: [Book], shelves: [Shelf]) {
        let calendar = Calendar.current
        let now = Date()
        let shelves = [
            Shelf(name: "Otherworlds", symbol: "moon.stars.fill", hue: 0.66),
            Shelf(name: "Slow Reads", symbol: "cup.and.saucer.fill", hue: 0.08),
        ]
        var generator = SeededGenerator(seed: 7)

        func daysAgo(_ days: Int, hour: Int = 21) -> Date {
            let day = calendar.date(byAdding: .day, value: -days, to: now) ?? now
            return calendar.date(bySettingHour: hour, minute: (days * 7 + hour) % 50, second: 0, of: day) ?? day
        }

        var books: [Book] = []
        for (index, seed) in seeds.enumerated() {
            var manga = SourceManga(key: "demo-\(index)", title: seed.title)
            manga.authors = [seed.author]
            manga.description = seed.summary
            manga.tags = seed.tags
            manga.status = seed.seriesStatus
            manga.viewer = seed.viewer
            let chapters = (1...seed.chapters).map { number in
                SourceChapter(key: "demo-\(index)-\(number)", chapterNumber: Double(number),
                              dateUploaded: Int64(daysAgo(seed.chapters - number).timeIntervalSince1970))
            }

            var link = SeriesLink(sourceKey: sourceKey, sourceName: sourceName, manga: manga)
            link.chapterCount = chapters.count
            link.chapters = chapters
            link.knownChapterKeys = chapters.map(\.key)
            link.readChapters = chapters.prefix(seed.read).map(\.key)
            if seed.read > 0 {
                let last = chapters[min(seed.read, chapters.count) - 1]
                link.lastChapterKey = last.key
                link.lastChapterTitle = last.displayTitle
            }

            var book = Book(title: seed.title, authors: [seed.author], status: seed.status)
            book.series = link
            book.subjects = seed.tags
            book.summary = seed.summary
            book.rating = seed.rating
            book.isFavorite = seed.rating == 5 && index % 2 == 1
            if let shelf = seed.shelf { book.shelfIDs = [shelves[shelf].id] }

            switch seed.status {
            case .finished:
                let span = max(4, seed.read / 6)
                book.dateAdded = daysAgo(seed.finishedDaysAgo + span + 10)
                book.dateStarted = daysAgo(seed.finishedDaysAgo + span)
                book.dateFinished = daysAgo(seed.finishedDaysAgo)
                book.sessions = sessions(chapters: seed.read, days: span, endingDaysAgo: seed.finishedDaysAgo,
                                         daysAgo: daysAgo, using: &generator)
            case .reading:
                let span = 6 + index * 3
                book.dateAdded = daysAgo(span + 6)
                book.dateStarted = daysAgo(span)
                book.sessions = sessions(chapters: seed.read, days: span, endingDaysAgo: index,
                                         daysAgo: daysAgo, using: &generator)
            case .abandoned:
                book.dateAdded = daysAgo(90)
                book.dateStarted = daysAgo(80)
                book.sessions = sessions(chapters: seed.read, days: 5, endingDaysAgo: 70, daysAgo: daysAgo, using: &generator)
            case .wantToRead:
                book.dateAdded = daysAgo(3 + index * 4)
            }
            // Each session finished the next chapter, so the history shows real chapter names.
            book.sessions = zip(book.sessions, chapters).map { session, chapter in
                var annotated = session
                annotated.chapterKey = chapter.key
                annotated.chapterTitle = chapter.displayTitle
                return annotated
            }
            books.append(book)
        }
        return (books, shelves)
    }

    /// One session per chapter, spread over `days` and ending `end` days ago.
    private static func sessions(chapters: Int, days: Int, endingDaysAgo end: Int,
                                 daysAgo: (Int, Int) -> Date, using generator: inout SeededGenerator) -> [ReadingSession] {
        guard chapters > 0, days > 0 else { return [] }
        return (0..<chapters).map { i in
            let dayOffset = end + Int(Double(chapters - 1 - i) * Double(days) / Double(chapters))
            let pages = Int.random(in: 18...42, using: &generator)
            let minutes = Double(pages) * Double.random(in: 0.2...0.4, using: &generator)
            return ReadingSession(date: daysAgo(dayOffset, Int.random(in: 7...23, using: &generator)),
                                  startPage: 0, endPage: pages, duration: minutes * 60)
        }
    }
}

/// Deterministic random numbers so the sample library looks the same every time.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
