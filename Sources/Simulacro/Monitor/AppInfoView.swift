import SwiftUI

extension PanelModel {
    /// Reads what the bundle and the data container of the chosen app say. Off the main thread: it measures folders.
    func loadAppInfo() {
        let app = app
        let subject = subject
        let target = target
        guard !app.isEmpty else {
            appInfo = []
            appInfoOf = subject
            appInfoLoading = false
            return
        }
        appInfoLoading = true
        DispatchQueue.global().async {
            let groups = target.isEmpty ? AppInfo.installed(app) ?? [] : DeviceData.info(app, device: target)
            // Of the simulator's the monitor tells as they happen.
            let crashes = target.isEmpty ? [] : DeviceData.crashes(app, device: target)
            DispatchQueue.main.async {
                guard subject == self.subject else { return }
                withAnimation(.smooth(duration: 0.25)) {
                    self.appInfo = groups
                    self.appInfoOf = subject
                    self.deviceCrashes = crashes
                    self.appInfoLoading = false
                }
            }
        }
    }
}

/// Everything that can be read of the chosen app without running it: identity, build, sizes, capabilities,
/// permissions and the frameworks it carries. A snapshot: ask again with Refresh.
struct AppInfoView: View {
    @Bindable var model: PanelModel

    /// The rows on show are another app's (or none were read yet): say it is reading instead of showing them.
    private var stale: Bool { model.appInfoOf != model.subject }

    var body: some View {
        Group {
            if stale || (model.appInfo.isEmpty && model.appInfoLoading) {
                // Measuring the bundle and the data folder takes a moment the first time.
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("appinfo.reading").font(.title3).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else if model.appInfo.isEmpty {
                ContentUnavailableView {
                    Label("appinfo.none", systemImage: "info.circle")
                } description: {
                    Text(Simctl.device == nil ? "appinfo.none_help" : "appinfo.device_help")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)  // or the bar floats halfway down the window
                .transition(.opacity)
            } else {
                List {
                    if let app = model.apps.first(where: { $0.id == model.app }) {
                        // Who this is about, before the rows.
                        HStack(spacing: 14) {
                            Image(nsImage: app.icon).resizable().frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: app.name).font(.title2.weight(.semibold))
                                Text(verbatim: app.id).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 6).listRowSeparator(.hidden)
                    }
                    if !model.deviceCrashes.isEmpty {
                        Section("appinfo.crashes") {
                            ForEach(model.deviceCrashes, id: \.self) { CrashCard(crash: $0, place: nil).listRowSeparator(.hidden) }
                        }
                    }
                    if model.target.isEmpty, !model.appInfo.contains(where: { $0.id == "running" }) {
                        Label("appinfo.connect_hint", systemImage: "bolt.horizontal").font(.callout).foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(model.appInfo) { group in
                        Section {
                            // The id carries the group: the same offset in two sections made the list repeat the first one's rows.
                            ForEach(group.rows.indices.map { (id: "\(group.id).\($0)", row: group.rows[$0]) }, id: \.id) { item in
                                let row = item.row
                                LabeledContent {
                                    Text(verbatim: row.value).textSelection(.enabled).multilineTextAlignment(.trailing)
                                } label: {
                                    Text(verbatim: row.id.isEmpty ? row.name : L("appinfo.row.\(row.id)"))
                                }
                            }
                        } header: {
                            Text(verbatim: L("appinfo.group.\(group.id)"))
                        }
                    }
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: stale)
        .safeAreaBar(edge: .top) {
            HStack(spacing: 12) {
                Button("monitor.refresh", systemImage: "arrow.clockwise") { model.loadAppInfo() }
                if model.appInfoLoading, !stale { ProgressView().controlSize(.small).transition(.opacity) }
                Spacer()
            }
            .glassBar()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ExportMenu(
                    exporter: model.exporter, enabled: !model.appInfo.isEmpty && !stale, help: "appinfo.copy_help",
                    text: {
                        let info = model.appInfo
                        return Exported(model.exportName("info", now: true)) { AppInfo.text(info) }
                    })
            }
        }
        .onAppear { model.loadAppInfo() }
        .onChange(of: model.subject) { model.loadAppInfo() }
    }
}
