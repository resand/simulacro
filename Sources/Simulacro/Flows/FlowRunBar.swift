import SwiftUI

/// Under the flow while it runs: which step it is on, with pause and stop. When it ends: how it went and why.
struct FlowRunBar: View {
    let model: PanelModel
    let values: [String: String]

    var body: some View {
        if model.flowRunning {
            // Which step it is on, out of how many, and for how long it has been going.
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(model.flowStep), total: Double(max(model.flowTotal, 1)))
                        .animation(.smooth(duration: 0.3), value: model.flowStep)
                    HStack(spacing: 8) {
                        if model.flowPaused {
                            Label("flows.paused", systemImage: "pause.circle.fill").font(.callout.weight(.semibold))
                        } else if model.flowStarting || model.flowStepText.hasPrefix("relaunch") {
                            // Said in words: the bar does not move while the app goes through its splash.
                            ProgressView().controlSize(.small)
                            Text("flows.starting_app").font(.callout.weight(.medium))
                        }
                        Text(verbatim: String(format: L("flows.step_of"), model.flowStep, model.flowTotal)).font(
                            .callout.weight(.medium))
                        Text(verbatim: model.flowStepText).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let started = model.flowStarted {
                            Text(started, style: .timer).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                if model.flowPaused {
                    Button("flows.continue", systemImage: "play.fill") { model.flowControl(nil) }.help("flows.continue_help")
                    Button("flows.next_step", systemImage: "forward.frame.fill") { model.flowControl("step") }
                        .help("flows.next_step_help")
                } else {
                    // Takes effect when the step in hand is done: a step is never cut halfway.
                    Button("flows.pause", systemImage: "pause.fill") { model.flowControl("pause") }.help("flows.pause_help")
                }
                Button("flows.stop_run", systemImage: "stop.fill") {
                    // `terminate` raises on a process that never started or already ended.
                    if model.flowProcess?.isRunning == true { model.flowProcess?.terminate() }
                }
                .help("flows.stop_run_help")
            }
            .glassBar()
        } else if !model.flowOutput.isEmpty {
            HStack {
                // Three ends, each with its own words and symbol: it finished, a step failed, or it was stopped.
                let state = model.flowStopped ? "stopped" : model.flowFailed ? "failed" : "passed"
                Label {
                    Text(
                        verbatim: state == "passed" || model.flowTotal == 0
                            ? L("flows.\(state)") : String(format: L("flows.\(state)_at"), max(model.flowStep, 1), model.flowTotal)
                    )
                    .fontWeight(.semibold)
                } icon: {
                    Image(
                        systemName: state == "passed"
                            ? "checkmark.circle.fill" : state == "failed" ? "xmark.octagon.fill" : "stop.circle.fill")
                }
                .foregroundStyle(state == "passed" ? Color.green : state == "failed" ? Color.red : Color.orange)
                if model.flowTotal > 0, let started = model.flowStarted, let ended = model.flowEnded {
                    // How many steps ran, how long it took, and when: by this Mac's clock and time zone.
                    Text(
                        verbatim: String(
                            format: L("flows.run_summary"), model.flowStep, model.flowTotal, Self.duration(model.flowSeconds),
                            started.formatted(date: .omitted, time: .standard), ended.formatted(date: .omitted, time: .standard),
                            TimeZone.current.abbreviation(for: started) ?? TimeZone.current.identifier)
                    )
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.tail)
                    .help(Text(verbatim: started.formatted(date: .complete, time: .complete)))
                }
                // The command prints where it left the screenshot of the failed step: a path nobody can click.
                if let shot = Flow.screenshot(in: model.flowOutput) {
                    Spacer()
                    Button("flows.open_screenshot", systemImage: "photo") { NSWorkspace.shared.open(shot) }
                    Button("flows.show_in_finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([shot]) }
                        .labelStyle(.iconOnly).help("flows.show_in_finder")
                }
            }
            if model.flowFailed, let reason = Flow.crashed(model.flowOutput) {
                // The step did not fail: the app died under it. The card above the tabs has the place in the code.
                Label(String(format: L("flows.app_crashed"), reason), systemImage: "exclamationmark.octagon.fill")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            if model.flowFailed, model.flowOutput.contains(Flow.notReadyNote) {
                Label("flows.not_ready", systemImage: "hourglass").font(.callout)
            }
            if model.flowFailed, Flow.startedElsewhere(model.flowOutput) {
                // Not a broken step: the app was left on another screen. Said plainly, with the way out next to it.
                HStack {
                    // Where to go, by the name the board gives the flow's first screen.
                    let first = Flow.steps(model.flowText).first?.line
                    let start = FlowMap.screenName(
                        written: first.flatMap { Flow.screens(model.flowText)[$0] },
                        detail: (model.flowMap?.shots.first?.image).flatMap { model.flowDetails[$0] })
                    Label {
                        Text(verbatim: start.map { String(format: L("flows.elsewhere_named"), $0) } ?? L("flows.elsewhere"))
                    } icon: {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                    .font(.callout)
                    Button("flows.restart_and_run", systemImage: "arrow.clockwise") { model.runFlow(values: values, restart: true) }
                        .buttonStyle(.glassProminent).help("flows.restart_and_run_help")
                }
            }
            ScrollView {
                Text(verbatim: model.flowOutput).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        }
    }

    /// "8.4 s" under a minute, "2 min 05 s" from there on: the same in every language.
    nonisolated static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if seconds < 59.95 { return String(format: "%.1f s", seconds) }
        if whole < 3600 { return String(format: "%d min %02d s", whole / 60, whole % 60) }
        return String(format: "%d h %02d min %02d s", whole / 3600, whole % 3600 / 60, whole % 60)
    }
}
