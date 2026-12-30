import Foundation

/// What each tab of the monitor is filtered by. The model keeps it and not the views: a tab's view is made again on every
/// visit, and the filter was lost by looking at another tab. Not saved: a new run of Simulacro starts without filters.
struct MonitorFilters {
    struct Requests {
        var text = "", onlyErrors = false
        var method = ""  // "" = all
        var host = ""  // "" = all domains
        /// The rows chosen in the list.
        var chosen: Set<NetEntry.ID> = []

        func matches(_ entry: NetEntry) -> Bool {
            (text.isEmpty || entry.url.localizedCaseInsensitiveContains(text)) && (!onlyErrors || entry.failed)
                && (method.isEmpty || entry.method == method) && (host.isEmpty || entry.host == host)
        }

        mutating func clear() { self = .init(chosen: chosen) }
    }
    struct Logs { var text = "", origin = "appweb" }
    struct Timeline { var text = "", kinds: Set<String> = [], onlyFailed = false }
    struct Screen { var text = "", onlyIdentified = false }

    var requests = Requests()
    var logs = Logs()
    var timeline = Timeline()
    var screen = Screen()
    var data = ""
    var memory = ""
}
