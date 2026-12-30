import Foundation

/// What waits for the user, for the ear: Siri says it, often with the iPhone in a pocket. The names
/// and the question follow the same setting as the lock screen.
func spokenWaiting(in threads: [ThreadItem], previews: Previews, isUnlocked: Bool) -> String {
    let waiting = threads.flatMap(\.waiting)
    guard let first = waiting.first else { return "Rien ne t'attend." }
    let isAlone = waiting.count == 1
    let count = isAlone ? "Un thread t'attend" : "\(waiting.count) threads t'attendent"
    guard previews.areShown(isUnlocked: isUnlocked) else {
        let way = previews == .never ? "Ouvre T3 Voix" : "Déverrouille ton iPhone"
        return "\(count). \(way) pour savoir \(isAlone ? "lequel" : "lesquels")."
    }
    let names = waiting.prefix(3).map { "« \($0.title) »" }.joined(separator: ", puis ")
    // More names are not remembered.
    let all = waiting.count > 3 ? "\(count). D'abord \(names)." : "\(count) : \(names)."
    return "\(all) \(isAlone ? "Il" : "Le premier") \(first.spokenNeed)"
}

private extension ThreadStore.Waiting {
    var title: String { agent?.title ?? thread.title }

    var spokenNeed: String {
        if (agent?.state ?? thread.state) == .waitingForApproval { return "demande une autorisation." }
        guard agent == nil, let question = thread.decisions.first ?? thread.asks else { return "attend ta réponse." }
        return "demande : \(question)"
    }
}
