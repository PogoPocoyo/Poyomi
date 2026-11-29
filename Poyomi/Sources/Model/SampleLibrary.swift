import Foundation

/// A small, realistic starter library so the app can be explored before adding real books.
enum SampleLibrary {
    private struct Seed {
        let title: String
        let author: String
        let pages: Int
        let year: Int
        let isbn: String
        let status: ReadingStatus
        let page: Int
        let rating: Int
        let finishedDaysAgo: Int
        let subjects: [String]
        let summary: String
        let shelf: Int?
    }

    private static let seeds: [Seed] = [
        Seed(title: "The Left Hand of Darkness", author: "Ursula K. Le Guin", pages: 304, year: 1969, isbn: "9780441478125",
             status: .reading, page: 142, rating: 0, finishedDaysAgo: 0, subjects: ["Science fiction", "Gender", "Diplomacy"],
             summary: "An envoy arrives on a frozen world whose people have no fixed sex, and must learn to trust across a gulf of culture, politics and ice.", shelf: 0),
        Seed(title: "Klara and the Sun", author: "Kazuo Ishiguro", pages: 303, year: 2021, isbn: "9780593318171",
             status: .reading, page: 58, rating: 0, finishedDaysAgo: 0, subjects: ["Literary fiction", "Artificial intelligence"],
             summary: "An observant artificial friend watches the human family she serves, trying to understand love, sacrifice and the generosity of the sun.", shelf: nil),
        Seed(title: "Middlemarch", author: "George Eliot", pages: 880, year: 1871, isbn: "9780141439549",
             status: .reading, page: 311, rating: 0, finishedDaysAgo: 0, subjects: ["Classics", "Provincial life", "Marriage"],
             summary: "A sweeping portrait of a provincial English town, its ambitions, its marriages and the quiet heroism of ordinary lives.", shelf: 1),
        Seed(title: "Piranesi", author: "Susanna Clarke", pages: 272, year: 2020, isbn: "9781635575637",
             status: .finished, page: 272, rating: 5, finishedDaysAgo: 18, subjects: ["Fantasy", "Mystery", "Labyrinths"],
             summary: "A gentle man catalogues the tides and statues of an endless house — until clues suggest the world is not what it seems.", shelf: 0),
        Seed(title: "Dune", author: "Frank Herbert", pages: 658, year: 1965, isbn: "9780441172719",
             status: .finished, page: 658, rating: 5, finishedDaysAgo: 64, subjects: ["Science fiction", "Ecology", "Politics"],
             summary: "On the desert planet Arrakis, a young heir is drawn into a war over the most valuable substance in the universe.", shelf: 0),
        Seed(title: "Station Eleven", author: "Emily St. John Mandel", pages: 333, year: 2014, isbn: "9780804172448",
             status: .finished, page: 333, rating: 4, finishedDaysAgo: 112, subjects: ["Post-apocalyptic", "Theatre", "Memory"],
             summary: "A travelling company of actors and musicians carries Shakespeare through a world remade after a pandemic.", shelf: nil),
        Seed(title: "The Remains of the Day", author: "Kazuo Ishiguro", pages: 245, year: 1989, isbn: "9780679731726",
             status: .finished, page: 245, rating: 4, finishedDaysAgo: 170, subjects: ["Literary fiction", "Memory", "Duty"],
             summary: "An English butler motors through the countryside, reflecting on loyalty, restraint and the life he chose not to live.", shelf: 1),
        Seed(title: "A Wizard of Earthsea", author: "Ursula K. Le Guin", pages: 183, year: 1968, isbn: "9780547773742",
             status: .finished, page: 183, rating: 5, finishedDaysAgo: 240, subjects: ["Fantasy", "Coming of age", "Magic"],
             summary: "A gifted, proud young mage unleashes a shadow upon the world and must pursue it across the islands of Earthsea.", shelf: 0),
        Seed(title: "The Name of the Rose", author: "Umberto Eco", pages: 536, year: 1980, isbn: "9780156001311",
             status: .abandoned, page: 120, rating: 0, finishedDaysAgo: 0, subjects: ["Historical mystery", "Monasteries"],
             summary: "A Franciscan friar investigates a series of deaths in an Italian abbey that guards a labyrinthine library.", shelf: nil),
        Seed(title: "Braiding Sweetgrass", author: "Robin Wall Kimmerer", pages: 408, year: 2013, isbn: "9781571313560",
             status: .wantToRead, page: 0, rating: 0, finishedDaysAgo: 0, subjects: ["Nature", "Botany", "Indigenous knowledge"],
             summary: "A botanist weaves scientific knowledge with Indigenous wisdom to show how plants and people can sustain one another.", shelf: 1),
        Seed(title: "Pachinko", author: "Min Jin Lee", pages: 496, year: 2017, isbn: "9781455563920",
             status: .wantToRead, page: 0, rating: 0, finishedDaysAgo: 0, subjects: ["Historical fiction", "Family saga"],
             summary: "Four generations of a Korean family make their lives in Japan across the twentieth century.", shelf: nil),
        Seed(title: "The Overstory", author: "Richard Powers", pages: 502, year: 2018, isbn: "9780393635522",
             status: .wantToRead, page: 0, rating: 0, finishedDaysAgo: 0, subjects: ["Literary fiction", "Trees", "Activism"],
             summary: "Nine strangers are drawn together by trees, and into a last stand to save the remaining old-growth forests.", shelf: nil),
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
            var book = Book(title: seed.title, authors: [seed.author], status: seed.status)
            book.pageCount = seed.pages
            book.publishYear = seed.year
            book.isbn = seed.isbn
            book.subjects = seed.subjects
            book.summary = seed.summary
            book.rating = seed.rating
            book.currentPage = seed.page
            book.isFavorite = seed.rating == 5 && index % 2 == 1
            if let shelf = seed.shelf { book.shelfIDs = [shelves[shelf].id] }

            switch seed.status {
            case .finished:
                let finished = seed.finishedDaysAgo
                let span = max(4, seed.pages / 40)
                book.dateAdded = daysAgo(finished + span + 10)
                book.dateStarted = daysAgo(finished + span)
                book.dateFinished = daysAgo(finished)
                book.sessions = sessions(pages: seed.pages, from: 0, days: span, endingDaysAgo: finished, daysAgo: daysAgo, using: &generator)
            case .reading:
                let span = 6 + index * 3
                book.dateAdded = daysAgo(span + 6)
                book.dateStarted = daysAgo(span)
                book.sessions = sessions(pages: seed.page, from: 0, days: span, endingDaysAgo: index, daysAgo: daysAgo, using: &generator)
            case .abandoned:
                book.dateAdded = daysAgo(90)
                book.dateStarted = daysAgo(80)
                book.sessions = sessions(pages: seed.page, from: 0, days: 5, endingDaysAgo: 70, daysAgo: daysAgo, using: &generator)
            case .wantToRead:
                book.dateAdded = daysAgo(3 + index * 4)
            }
            books.append(book)
        }
        if let first = books.firstIndex(where: { $0.status == .reading }) {
            books[first].notes = [
                BookNote(text: "Light is the left hand of darkness, and darkness the right hand of light.", page: 233, isQuote: true, date: daysAgo(1)),
                BookNote(text: "The sledge journey chapters are the heart of the book so far — trust built in silence.", page: 140, isQuote: false, date: daysAgo(0)),
            ]
        }
        return (books, shelves)
    }

    private static func sessions(pages: Int, from start: Int, days: Int, endingDaysAgo end: Int,
                                 daysAgo: (Int, Int) -> Date, using generator: inout SeededGenerator) -> [ReadingSession] {
        guard pages > start, days > 0 else { return [] }
        let count = min(days, max(1, (pages - start) / 18))
        var result: [ReadingSession] = []
        var page = start
        for i in 0..<count {
            let remainingSessions = count - i
            let chunk = i == count - 1 ? pages - page : max(4, (pages - page) / remainingSessions + Int.random(in: -6...8, using: &generator))
            let endPage = min(pages, page + chunk)
            let dayOffset = end + Int(Double(count - 1 - i) * Double(days) / Double(count))
            let minutes = Double(endPage - page) * Double.random(in: 1.4...2.4, using: &generator)
            result.append(ReadingSession(date: daysAgo(dayOffset, Int.random(in: 7...22, using: &generator)),
                                         startPage: page, endPage: endPage, duration: minutes * 60))
            page = endPage
        }
        return result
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
