import Foundation

/// The services of iOS a simulator can start without: fewer processes and less memory for the same app.
/// They are turned off inside the simulator, which remembers it, and it takes a restart to notice.
enum Services {
    struct Group: Identifiable {
        let id: String
        let icon: String
        let names: [String]  // without "com.apple."
    }

    /// Only what was tried on iOS 27.0 with apps still opening. Never add `sleepd` (the home screen retries it without
    /// end), `financed` (`passd` crashes) or `nanoregistryd` (no app opens); `sharingd` and `mediaanalysisd` stay out
    /// because the share sheet and Photos use them.
    static let groups = [
        Group(
            id: "siri", icon: "sparkles",
            names: [
                "assistantd", "siriknowledged", "siriinferenced", "siri.context.service", "assistant_cdmd", "voicebankingd", "parsecd",
                "parsec-fbf", "intelligenceflowd", "intelligenceplatformd", "generativeexperiencesd", "suggestd", "peopled",
                "textunderstandingd", "hybridsearchd", "spotlightknowledged.updater", "triald", "biomesyncd",
            ]),
        Group(id: "health", icon: "heart", names: ["healthd", "healthappd", "fitcore", "fitnesscoachingd", "fitnessintelligenced"]),
        Group(id: "home", icon: "house", names: ["homed", "homeeventsd", "tvremoted"]),
        Group(id: "watch", icon: "applewatch", names: ["nanotimekitcompaniond", "nanoprefsyncd.2", "nanoregistrylaunchd", "wcd"]),
        Group(
            id: "store", icon: "gamecontroller",
            names: ["gamed", "amsengagementd", "itunescloudd", "jetpackassetd", "ap.promotedcontentd", "ap.adprivacyd"]),
        Group(id: "maps", icon: "map", names: ["weatherd", "navd", "carkitd"]),
        Group(
            id: "family", icon: "hourglass",
            names: ["ScreenTimeAgent", "ScreenTimeSettingsAgent", "UsageTrackingAgent", "FamilyControlsAgent"]),
        Group(id: "mail", icon: "envelope", names: ["email.maild", "avatarsd", "sociallayerd", "businessservicesd"]),
        Group(
            id: "icloud", icon: "icloud",
            names: [
                "cloudd", "syncdefaultsd", "cmfsyncagent", "SafariBookmarksSyncAgent", "cksharingmanagementd", "appleaccountd",
                "familycircled", "identityservicesd", "ids_simd", "findmy.findmylocated", "replicatord", "fileindexerd",
            ]),
    ]

    /// Everything but iCloud, which more apps use than say so.
    static let recommended = Set(groups.map(\.id)).subtracting(["icloud"])

    /// The services that are off, from `launchctl print-disabled system`.
    static func disabled(in printed: String) -> Set<String> {
        Set(
            printed.split(separator: "\n").filter { $0.hasSuffix("=> disabled") }
                .compactMap { $0.split(separator: "\"").dropFirst().first.map(String.init) })
    }

    /// The groups with a service off. One is enough: turning the group on again has to be on offer even if it was left halfway.
    static func off(from printed: String) -> Set<String> {
        let disabled = disabled(in: printed)
        return Set(groups.filter { $0.names.contains { disabled.contains("com.apple.\($0)") } }.map(\.id))
    }

    /// How many services are off and how many of those are in fact running, from `print-disabled` and `launchctl list`:
    /// what was turned off without a restart goes on running.
    static func check(printed: String, list: String) -> (off: Int, running: Int) {
        let off = disabled(in: printed).intersection(groups.flatMap(\.names).map { "com.apple.\($0)" })
        let running = list.split(separator: "\n").map { $0.split(separator: "\t") }.filter { $0.count == 3 && Int($0[0]) != nil }
        return (off.count, off.intersection(running.map { String($0[2]) }).count)
    }

    /// What `launchctl` has to be told to leave exactly these groups off; empty when they already are. One call per
    /// service: given several it answers 0 and only does the first.
    static func changes(from printed: String, off wanted: Set<String>) -> [[String]] {
        let disabled = disabled(in: printed)
        return groups.flatMap { group in
            let off = wanted.contains(group.id)
            return group.names.map { "com.apple.\($0)" }.filter { disabled.contains($0) != off }
                .map { [off ? "disable" : "enable", "system/\($0)"] }
        }
    }
}

extension PanelModel {
    func readServices() {
        let id = udid
        guard target.isEmpty, !id.isEmpty else { return }
        Simctl.run(["spawn", id, "launchctl", "print-disabled", "system"]) { status, out, _ in
            guard status == 0, id == self.udid else { return }
            self.servicesOff = Services.off(from: out)
            Simctl.run(["spawn", id, "launchctl", "list"]) { status, list, _ in
                guard id == self.udid else { return }
                self.servicesCheck = status == 0 ? Services.check(printed: out, list: list) : nil
            }
        }
    }

    /// Leaves exactly these groups off and restarts the simulator, which is when it takes effect. If they could not all
    /// be written it says so and restarts nothing.
    func applyServices(off wanted: Set<String>) {
        guard target.isEmpty else {
            error = L("panel.not_on_device")
            return
        }
        let id = udid
        guard !id.isEmpty else {
            error = L("panel.no_simulator")
            return
        }
        guard Confirm.ask(L("panel.restart_title"), L("panel.services_message"), button: L("panel.restart")) else { return }
        busy = L("panel.services_applying")
        Task {
            let changes = Services.changes(from: await launchctl(["print-disabled", "system"], on: id), off: wanted)
            await withTaskGroup(of: Void.self) { group in
                for (index, change) in changes.enumerated() {
                    if index >= 6 { await group.next() }  // six at a time
                    group.addTask { _ = await self.launchctl(change, on: id) }
                }
            }
            let printed = await launchctl(["print-disabled", "system"], on: id)
            busy = ""
            // An empty answer is a simulator that did not reply, not one with everything on.
            guard !printed.isEmpty, Services.changes(from: printed, off: wanted).isEmpty else {
                error = L("panel.services_failed")
                servicesFailed = true
                return readServices()
            }
            servicesDraft = nil
            servicesFailed = false
            servicesOff = wanted
            servicesCheck = nil  // until it is read again after the restart
            reboot(id)
        }
    }

    private func launchctl(_ arguments: [String], on id: String) async -> String {
        await withCheckedContinuation { done in
            Simctl.run(["spawn", id, "launchctl"] + arguments) { _, out, _ in done.resume(returning: out) }
        }
    }
}
