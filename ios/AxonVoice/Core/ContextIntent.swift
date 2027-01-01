import Foundation

/// Which context blocks a request probably needs: simple keyword heuristics in English
/// and Spanish, case- and accent-insensitive, on whole words.
struct ContextNeeds: OptionSet, Sendable, Equatable {
    let rawValue: Int
    static let calendar = ContextNeeds(rawValue: 1 << 0)
    static let reminders = ContextNeeds(rawValue: 1 << 1)
    static let github = ContextNeeds(rawValue: 1 << 2)
    static let all: ContextNeeds = [.calendar, .reminders, .github]

    static func detect(in request: String) -> ContextNeeds {
        let words = normalizedWords(request)
        let joined = " " + words.joined(separator: " ") + " "
        func hits(_ terms: [String]) -> Bool {
            terms.contains { term in
                term.contains(" ") ? joined.contains(" \(term) ") : words.contains(term)
            }
        }
        var needs: ContextNeeds = []
        if hits(overview) { needs = [.calendar, .reminders] }
        if hits(calendarTerms) { needs.insert(.calendar) }
        if hits(reminderTerms) { needs.insert(.reminders) }
        if hits(githubTerms) { needs.insert(.github) }
        if hits(fullBrief) { needs = .all }
        return needs
    }

    static func normalizedWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-#")).inverted)
            .filter { !$0.isEmpty }
    }

    private static let overview = [
        "plate", "plan", "planning", "day", "afternoon", "morning", "evening", "tonight", "next",
        "busy", "free", "todo", "to-do", "agenda", "what's next", "whats next",
        "dia", "tarde", "manana", "noche", "pendientes", "planifica", "planificar", "siguiente", "ocupado", "libre",
    ]
    private static let calendarTerms = [
        "calendar", "meeting", "meetings", "schedule", "event", "events", "appointment", "calls",
        "today", "tomorrow", "when", "standup", "lunch", "dinner",
        "calendario", "reunion", "reuniones", "cita", "citas", "evento", "eventos", "hoy", "cuando", "horario",
    ]
    private static let reminderTerms = [
        "remind", "reminder", "reminders", "task", "tasks", "due", "list", "errand", "errands", "need to",
        "recordatorio", "recordatorios", "recuerdame", "recordar", "tarea", "tareas", "pendiente", "lista",
    ]
    private static let githubTerms = [
        "github", "pr", "prs", "pull", "merge", "merged", "ci", "build", "builds", "repo", "repos", "deploy",
        "release", "review", "reviews", "checks", "mesh", "axon", "genoma", "synapse", "pulse", "grid",
        "bb-site", "steermesh", "commit", "commits", "pipeline", "revision", "despliegue",
    ]
    private static let fullBrief = [
        "brief", "briefing", "catch me up", "status", "summary", "overview", "what's up", "whats up",
        "resumen", "ponme al dia", "estado",
    ]
}
