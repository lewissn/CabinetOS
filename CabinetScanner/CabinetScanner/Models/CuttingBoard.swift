import Foundation

// MARK: - Production board
//
// GET /api/board: the cutting-day board the website draws at /board. Read-only
// here. Stages only move with ShopVOX's steps, and booking days is an office
// task on the website.

struct ProductionBoardResponse: Decodable {
    let ok: Bool
    let board: CuttingBoard
    let notes: [String]
}

struct CuttingBoard: Decodable {
    let today: String
    let weeks: [Week]
    /// Waiting at Scheduled, no cutting day.
    let needsDay: [BoardCard]
    /// The cutting day has passed and production hasn't started. The server
    /// stopped sending it on 24 Nov 2026: those jobs are taken as cut and
    /// show under In production, so this is empty from a current server.
    let missed: [BoardCard]
    /// Booked beyond the weeks shown.
    let later: [BoardCard]
    let inProduction: [BoardCard]
    /// Ready to pack, until despatched or collected.
    let completed: [BoardCard]

    private enum CodingKeys: String, CodingKey {
        case today, weeks, needsDay, missed, later, inProduction, completed
    }

    /// A list the server leaves out reads as empty, so one list changing on
    /// the website doesn't take the whole board down with it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        today = try c.decode(String.self, forKey: .today)
        weeks = try c.decode([Week].self, forKey: .weeks)
        needsDay = try c.decodeIfPresent([BoardCard].self, forKey: .needsDay) ?? []
        missed = try c.decodeIfPresent([BoardCard].self, forKey: .missed) ?? []
        later = try c.decodeIfPresent([BoardCard].self, forKey: .later) ?? []
        inProduction = try c.decodeIfPresent([BoardCard].self, forKey: .inProduction) ?? []
        completed = try c.decodeIfPresent([BoardCard].self, forKey: .completed) ?? []
    }

    struct Week: Decodable, Identifiable {
        /// The Monday.
        let weekOf: String
        /// Monday to Friday; null is a bank holiday.
        let days: [BoardDay?]

        var id: String { weekOf }
    }
}

struct BoardDay: Decodable, Identifiable {
    let date: String
    /// "mdf", "signature" or "either".
    let type: String
    let isToday: Bool
    let isPast: Bool
    let cards: [BoardCard]
    let used: Streams
    /// Cards on the day with no m².
    let unknownM2: Int
    let target: Streams
    let ceiling: Streams
    let collections: [String]
    let events: [Event]
    /// Each material and thickness cut on the day ("Sage · 18 mm"), largest
    /// first. Nil from an older server.
    let colours: [Board]?
    /// Rough sheets the day cuts, all boards together. Nil from an older server.
    let sheets: Int?
    /// Panels cut on the day, from the jobs with an ERP export.
    let parts: Int?

    /// One material and thickness on the day.
    struct Board: Decodable, Hashable {
        /// "Sage · 18 mm"
        let colour: String
        let areaM2: Double
        /// About how many sheets: its m² ÷ 2.5, rounded up once for the day.
        /// Nil from an older server.
        let sheets: Int?

        /// "Sage 18 mm"
        var name: String { colour.replacingOccurrences(of: " · ", with: " ") }
    }

    struct Streams: Decodable {
        let mdf: Double
        let signature: Double
    }

    struct Event: Decodable, Hashable {
        let kind: String
        let title: String
    }

    var id: String { date }
}

struct BoardCard: Decodable, Identifiable {
    /// Unique on the board: a split job has a card per cutting session.
    let key: String
    let jobId: String
    let customer: String?
    let salesOrderNumber: String?
    let shopifyOrderNumber: String?
    let carrier: String?
    let despatchDate: String?
    let step: Step?
    let group: String?
    let areaM2: Double?
    /// On a ShopVOX production date, not booked on the board.
    let tentative: Bool
    /// Warnings, as sentences.
    let flags: [String]

    struct Step: Decodable {
        let name: String
        let state: String
    }

    var id: String { key }
}
