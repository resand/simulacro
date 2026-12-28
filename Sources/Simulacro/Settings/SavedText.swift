import SwiftUI

/// Texts typed again and again in tests (a user, a password, a key), written into the app with one press.
extension PanelModel {
    /// Types it into the field that has the keyboard in the chosen app. Where that cannot be (the app is not connected, or no
    /// field is active), or if asked to, it is left in the simulator's clipboard. Never noted in the session.
    func enter(_ action: SavedAction, copying: Bool = false) {
        // A library from before this does not look at whom the text is for, and would type it in whatever app is in front.
        let old = sessions.contains { $0.running && $0.device == target && Status.outdated(start: $0.start, library: libraryDate) }
        let app = app
        let live = connected && !copying && !old
        error = ""
        Task {
            guard let text = action.secret ? await blocking({ Secret.load(action.id) }) : action.value else {
                error = String(format: L("panel.text.missing"), action.title)
                return
            }
            let problem = await blocking { () -> String? in
                guard live else { return "" }
                switch Remote.request("type", ["text": text, "app": app, "secret": action.secret]) {
                case .success: return nil
                // Connected and silent: it is not the one in front.
                case .failure(let failure): return failure.silent ? Remote.otherApp : failure.message
                }
            }
            guard let problem else { return say(String(format: L("panel.text.typed"), action.title), for: 4) }
            // Nor in the clipboard: the app in front, which is not the one it is for, could read it.
            if problem == Remote.otherApp {
                error = String(format: L("panel.text.other_app"), action.title)
                return
            }
            Simctl.run(["pbcopy", "booted"], stdin: text) { status, _, stderr in
                self.error = Self.problem(status, stderr)
                if status == 0 { self.say(String(format: L("panel.text.copied"), action.title), for: 6) }
            }
        }
    }
}

extension SavedAction {
    /// What the menu of kinds shows: a secret text is a choice of its own.
    var choice: String { secret ? "secret" : kind }

    /// Changes the kind and keeps the value, except out of a secret: that would be a way to read it, so it is forgotten.
    /// Returns why the keychain did not take it, and then nothing changes.
    mutating func turn(into choice: String) -> String? {
        guard choice != self.choice else { return nil }
        if secret {
            Secret.delete(id)
            value = ""
        }
        if choice == "secret", !value.isEmpty {
            if let problem = Secret.save(value, for: id, label: Secret.savedText) { return problem }
            value = Self.hidden
        }
        secret = choice == "secret"
        kind = secret ? "text" : choice
        if kind != "text" { app = "" }
        return nil
    }
}

extension PanelModel {
    func turn(_ id: UUID, into choice: String) {
        guard let index = actions.firstIndex(where: { $0.id == id }) else { return }
        var action = actions[index]
        if action.secret, choice != "secret", !action.value.isEmpty {
            let title = String(format: L("settings.text.forget_title"), action.title)
            guard Confirm.ask(title, L("settings.text.forget_message"), button: L("settings.text.forget")) else { return }
        }
        error = action.turn(into: choice) ?? ""
        // Asking runs the app meanwhile: the list may be another by now.
        if let index = actions.firstIndex(where: { $0.id == id }) { actions[index] = action }
    }
}

/// The text of a saved action in Settings, and the app it is for.
struct SavedTextRow: View {
    let model: PanelModel
    let id: UUID  // apart from `action`, a binding into an array it may already have left
    @Binding var action: SavedAction
    @State private var typed = ""
    @State private var problem = ""

    var body: some View {
        if action.secret {
            SecureField(
                "settings.value", text: $typed, prompt: action.value.isEmpty ? Text("settings.text.prompt") : Text(verbatim: action.value)
            )
            .labelsHidden().onChange(of: typed) { keep() }
            Text(problem.isEmpty ? L("settings.text.keychain") : problem)
                .font(.caption).foregroundStyle(problem.isEmpty ? Color.secondary : .red)
        } else {
            TextField("settings.value", text: $action.value, prompt: Text("settings.text.prompt")).labelsHidden()
        }
        Picker("settings.text.app", selection: $action.app) {
            Text("settings.text.any_app").tag("")
            ForEach(apps, id: \.self) { bundle in Text(verbatim: model.apps.first { $0.id == bundle }?.name ?? bundle).tag(bundle) }
        }
        .fixedSize()
    }

    /// Those of the simulator, and the one it is for even if it is not there now.
    private var apps: [String] {
        let here = model.apps.map(\.id)
        return action.app.isEmpty || here.contains(action.app) ? here : [action.app] + here
    }

    /// As it is typed, like the other fields. Waiting for Return or for the field to lose the keyboard lost it: on the Mac a
    /// press on a button, a menu or the panel does neither, and the text was never saved.
    private func keep() {
        guard let index = model.actions.firstIndex(where: { $0.id == id }) else { return }
        if typed.isEmpty { Secret.delete(id) }
        problem = typed.isEmpty ? "" : Secret.save(typed, for: id, label: Secret.savedText) ?? ""
        model.actions[index].value = typed.isEmpty || !problem.isEmpty ? "" : SavedAction.hidden
    }
}
