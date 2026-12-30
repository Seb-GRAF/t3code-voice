import Foundation

/// A time without alerts. It always has an end.
struct AlertPause: Equatable {
    let title: String
    let end: Date

    /// An hour, then the evening and the mornings that are further away, until tomorrow's.
    static func choices(at now: Date, calendar: Calendar = .current) -> [AlertPause] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        func time(_ hour: Int, on day: Date) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }
        let hour = AlertPause(title: "1 heure", end: now + 3600)
        let later = [
            AlertPause(title: "Ce matin", end: time(8, on: now)),
            AlertPause(title: "Ce soir", end: time(19, on: now)),
            AlertPause(title: "Demain matin", end: time(8, on: tomorrow)),
        ].filter { $0.end > hour.end }
        return [hour] + later.prefix(2)
    }
}
