import SwiftUI

/// Edits a request from the monitor and has the connected app send it again.
struct ResendView: View {
    @Bindable var model: PanelModel
    @State var draft: Resend
    @State private var note = ""
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("settings.mock_method", text: $draft.method).frame(maxWidth: 160)
                TextField("URL", text: $draft.url, axis: .vertical).lineLimit(1...4).font(.callout.monospaced())
            }
            Section("monitor.request_headers") {
                TextEditor(text: $draft.headers).font(.callout.monospaced()).frame(minHeight: 90)
                    .accessibilityLabel("monitor.request_headers")
            }
            Section {
                TextEditor(text: $draft.body).font(.callout.monospaced()).frame(minHeight: 120)
                    .accessibilityLabel("monitor.request_body")
            } header: {
                Text("monitor.request_body")
            } footer: {
                // Said up front: sending an empty body in its place without a word would look like the app's bug.
                if draft.bodyLost { Label("monitor.resend.body_lost", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if !note.isEmpty {
                Label(note, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(failed ? .orange : .secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("monitor.resend.send") { send() }.help("monitor.resend.send_help")
            }
        }
    }

    private func send() {
        switch draft.payload {
        case .failure(let problem):
            failed = true
            note = L("monitor.resend.problem.\(problem.rawValue)")
        case .success(let payload):
            // Loose JSON is not `Sendable`: it crosses to the background as bytes, and only the failure comes back.
            let bytes = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
            DispatchQueue.global(qos: .userInitiated).async {
                let payload = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
                var problem: Remote.Failure?
                if case .failure(let failure) = Remote.request("request", payload) { problem = failure }
                let failure = problem
                DispatchQueue.main.async {
                    if let failure {
                        failed = true
                        note = failure.silent ? L("monitor.resend.no_app") : failure.message
                    } else {
                        dismiss()  // the new request shows up in the list like any other
                    }
                }
            }
        }
    }
}
