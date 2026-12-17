// Warm Editorial Settings: clean end-user Destinations and System Health panes.
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case destinations = "Destinations"
    case health = "System Health"
    var id: String { rawValue }
}

struct SettingsView: View {
    @State private var tab: SettingsTab = .destinations

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings")
                    .font(Theme.serifTitle(20))
                    .foregroundStyle(Theme.ink)
                Spacer()
                HStack(spacing: 2) {
                    ForEach(SettingsTab.allCases) { item in
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { tab = item }
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 12, weight: tab == item ? .semibold : .medium))
                                .foregroundStyle(tab == item ? Theme.ink : Theme.inkSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(tab == item ? Theme.elevated : Color.clear))
                                .shadow(color: tab == item ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Theme.elevatedMuted, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            }
            .padding(.horizontal, 22)
            .frame(height: 54)
            .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            Group {
                switch tab {
                case .destinations:
                    IntegrationsSettings()
                case .health:
                    HealthSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.canvas)
        .frame(width: 560, height: 540)
    }
}

// MARK: - Destinations

struct IntegrationsSettings: View {
    @EnvironmentObject var state: AppState
    @State private var notionToken = ""
    @State private var notionDB = ""
    @State private var googleClientID = ""
    @State private var googleClientSecret = ""
    @State private var gdriveFolder = ""
    @State private var gdocsFolder = ""
    @State private var driveSummary = true
    @State private var driveTranscript = true
    @State private var driveRecording = false
    @State private var creatingFolder = false
    @State private var connecting = false
    @State private var notionConnecting = false
    @State private var notionDatabases: [NotionDatabase] = []
    @State private var loadingDatabases = false
    @State private var showNotionAdvanced = false
    @State private var showGoogleAdvanced = false
    @State private var toast: (text: String, isError: Bool)?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    autoSaveCard
                    notionCard
                    googleCard
                }
                .padding(22)
                .padding(.bottom, toast == nil ? 0 : 44)
            }

            if let toast {
                toastBanner(toast.text, isError: toast.isError)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: toast?.text)
        .task {
            await state.refreshIntegrations()
            await loadSavedFields()
        }
        .onChange(of: state.integrationsChanges) {
            guard connecting, let google = state.integrations?.google, google.connecting != true else { return }
            connecting = false
            if google.connected {
                showToast("Google account connected.")
            } else {
                showToast("Google connect failed: \(google.error ?? "unknown error")", isError: true)
            }
        }
        .task(id: "\(state.integrations?.notion.connected == true)-\(state.integrationsChanges)") {
            if state.integrations?.notion.connected == true {
                notionConnecting = false
                await loadNotionDatabases()
            } else {
                notionDatabases = []
            }
        }
    }

    // MARK: Auto-save card

    private var autoSaveCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-save after meetings")
                    .font(Theme.serifHeading(15.5))
                    .foregroundStyle(Theme.ink)
                Text("Finished summaries are sent automatically to enabled destinations.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSecondary)
            }

            VStack(spacing: 0) {
                let outputs = state.integrations?.outputs ?? []
                ForEach(Array(outputs.enumerated()), id: \.element.id) { idx, integ in
                    if idx > 0 { Divider().overlay(Theme.hairline) }
                    HStack(spacing: 10) {
                        serviceIcon(for: integ.key)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(integ.label)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            Text(integ.configured ? "Ready" : "Connect below to enable")
                                .font(.system(size: 11))
                                .foregroundStyle(integ.configured ? Theme.sage : Theme.inkTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: binding(for: integ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 9)
                }
            }
        }
        .padding(16)
        .editorialCard()
    }

    // MARK: Notion card

    private var notionCard: some View {
        let notion = state.integrations?.notion
        let connected = notion?.connected == true
        let workspace = (notion?.workspaceName ?? "").isEmpty ? "Notion" : notion!.workspaceName

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                serviceIcon(for: "notion")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notion")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    statusBadge(connected ? "Connected · \(workspace)" : "Not connected", ok: connected)
                }
                Spacer()
                if notion?.oauthAvailable == true {
                    if connected {
                        Button("Disconnect") { disconnectNotion() }
                            .buttonStyle(EditorialSecondaryButtonStyle())
                    } else if notionConnecting {
                        Button("Cancel") { notionConnecting = false }
                            .buttonStyle(EditorialSecondaryButtonStyle())
                    } else {
                        Button("Connect Notion") { connectNotion() }
                            .buttonStyle(EditorialPrimaryButtonStyle())
                    }
                }
            }

            if notion?.oauthAvailable == true {
                if notionConnecting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in to Notion in your browser…")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if connected {
                    Divider().overlay(Theme.hairline)
                    HStack(spacing: 8) {
                        Text("Database")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.inkSecondary)
                        Spacer()
                        Picker("", selection: notionDatabaseBinding) {
                            Text("Choose a database…").tag("")
                            ForEach(notionDatabases) { db in
                                Text(db.title).tag(db.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 240)

                        Button {
                            Task { await loadNotionDatabases() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingDatabases)
                        .help("Refresh databases")
                    }

                    if !loadingDatabases && notionDatabases.isEmpty {
                        HStack(spacing: 8) {
                            Text("No databases shared yet.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.inkSecondary)
                            Spacer()
                            Button("Share a database") { connectNotion() }
                                .buttonStyle(EditorialSecondaryButtonStyle())
                        }
                        .padding(10)
                        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if let db = selectedNotionDatabase, db.dateProperty.isEmpty {
                        Text("This database has no date column — notes will be filed without a date.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }

                advancedDisclosure("Advanced: manual integration token", isExpanded: $showNotionAdvanced) {
                    notionManualFields
                }
            } else {
                Divider().overlay(Theme.hairline)
                notionManualFields
            }
        }
        .padding(16)
        .editorialCard()
    }

    @ViewBuilder
    private var notionManualFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            editorialField("Integration token") {
                SecureField("Leave blank to keep saved token", text: $notionToken)
            }
            editorialField("Database ID") {
                TextField("32-character Notion database ID", text: $notionDB)
            }
            HStack {
                Spacer()
                Button("Save Notion Settings") {
                    var notion: [String: Any] = ["database_id": notionDB]
                    if !notionToken.isEmpty { notion["token"] = notionToken }
                    save(["outputs": ["notion": notion]])
                }
                .buttonStyle(EditorialSecondaryButtonStyle())
            }
        }
        .padding(.top, 6)
    }

    // MARK: Google card

    private var googleCard: some View {
        let google = state.integrations?.google
        let connected = google?.connected == true

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                serviceIcon(for: "gdrive")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Docs & Drive")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    statusBadge(connected ? "Connected" : "Not connected", ok: connected)
                }
                Spacer()
                if !connected {
                    Button(connecting ? "Waiting for browser…" : "Connect Google") {
                        connectGoogle()
                    }
                    .buttonStyle(EditorialPrimaryButtonStyle())
                    .disabled(connecting)
                } else if !gdriveFolder.isEmpty,
                          let url = URL(string: "https://drive.google.com/drive/folders/\(gdriveFolder)") {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text("Open Folder")
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(Theme.elevatedMuted, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                    }
                }
            }

            if !connected && google?.clientConfigured == false {
                Text("No Google OAuth client is bundled in this build. Add a desktop client under Advanced below.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if connected {
                Divider().overlay(Theme.hairline)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upload folder")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text(gdriveFolder.isEmpty
                             ? "Uploads currently go to My Drive root."
                             : "Using a dedicated Meeting Scribe folder.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer()
                    Button(creatingFolder ? "Setting up…" : "Use Meeting Scribe Folder") {
                        setupDriveFolder()
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .disabled(creatingFolder)
                }
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 8) {
                Text("Files to upload to Drive")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                driveToggleRow("Meeting summary", subtitle: "Formatted markdown notes",
                               isOn: driveChoice("summary", value: $driveSummary))
                driveToggleRow("Full transcript", subtitle: "Speaker-labeled conversation text",
                               isOn: driveChoice("transcript", value: $driveTranscript))
                driveToggleRow("Audio recording (FLAC)", subtitle: "Separate mic and system audio tracks",
                               isOn: driveChoice("recording", value: $driveRecording))
            }

            advancedDisclosure("Advanced: folder IDs & OAuth client", isExpanded: $showGoogleAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    editorialField("Drive folder ID") {
                        TextField("Empty = My Drive root", text: $gdriveFolder)
                    }
                    editorialField("Docs folder ID") {
                        TextField("Empty = My Drive root", text: $gdocsFolder)
                    }
                    HStack {
                        Spacer()
                        Button("Save Folder IDs") {
                            save(["outputs": ["gdrive": ["folder_id": gdriveFolder],
                                              "gdocs": ["folder_id": gdocsFolder]]])
                        }
                        .buttonStyle(EditorialSecondaryButtonStyle())
                    }

                    if !connected {
                        Divider().overlay(Theme.hairline)
                        editorialField("OAuth client ID") {
                            TextField("Desktop app client ID", text: $googleClientID)
                        }
                        editorialField("OAuth client secret") {
                            SecureField("Client secret", text: $googleClientSecret)
                        }
                        HStack {
                            Text("Env overrides must be cleared separately.")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.inkTertiary)
                            Spacer()
                            Button("Use Shared Client") {
                                googleClientID = ""
                                googleClientSecret = ""
                                save(["google": ["client_id": NSNull(), "client_secret": NSNull()]])
                            }
                            .buttonStyle(EditorialSecondaryButtonStyle())
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(16)
        .editorialCard()
    }

    // MARK: Small UI helpers

    private func driveToggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private func serviceIcon(for key: String) -> some View {
        let (symbol, tint): (String, Color) = {
            switch key {
            case "markdown": return ("doc.text", Theme.inkSecondary)
            case "notion": return ("book.pages", Theme.ink)
            case "gdocs": return ("doc.richtext", Color(nsColor: .systemBlue))
            case "gdrive": return ("externaldrive.badge.icloud", Theme.sage)
            default: return ("square.and.arrow.up", Theme.inkSecondary)
            }
        }()
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.elevatedMuted)
                .frame(width: 30, height: 30)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
        }
    }

    private func statusBadge(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(ok ? Theme.sage : Theme.inkTertiary)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ok ? Theme.sage : Theme.inkSecondary)
        }
    }

    private func editorialField<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
            field()
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
        }
    }

    private func advancedDisclosure<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(Theme.hairline)
            Button {
                withAnimation(.easeOut(duration: 0.16)) { isExpanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Theme.inkTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded.wrappedValue {
                content()
            }
        }
    }

    private func toastBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isError ? Theme.amber : Theme.sage)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.hudText)
                .lineLimit(2)
            Button {
                toast = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.hudText.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.hudBg, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
    }

    private func showToast(_ text: String, isError: Bool = false) {
        toastTask?.cancel()
        toast = (text, isError)
        toastTask = Task {
            try? await Task.sleep(for: .seconds(isError ? 5 : 3))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    // MARK: Actions & bindings

    private static func sameNotionID(_ a: String, _ b: String) -> Bool {
        a.replacingOccurrences(of: "-", with: "") == b.replacingOccurrences(of: "-", with: "")
    }

    private var selectedNotionDatabase: NotionDatabase? {
        guard let current = state.integrations?.notion.databaseId, !current.isEmpty else { return nil }
        return notionDatabases.first { Self.sameNotionID($0.id, current) }
    }

    private var notionDatabaseBinding: Binding<String> {
        Binding(
            get: { selectedNotionDatabase?.id ?? "" },
            set: { id in
                guard let db = notionDatabases.first(where: { $0.id == id }) else { return }
                Task {
                    do {
                        try await state.client?.setNotionDatabase(db)
                        await state.refreshIntegrations()
                        showToast("Notes will go to \(db.title).")
                    } catch {
                        showToast("Save failed: \(error.localizedDescription)", isError: true)
                    }
                }
            })
    }

    private func loadNotionDatabases() async {
        loadingDatabases = true
        defer { loadingDatabases = false }
        do {
            notionDatabases = try await state.client?.notionDatabases() ?? []
        } catch {
            showToast("Could not load Notion databases: \(error.localizedDescription)", isError: true)
        }
    }

    private func connectNotion() {
        notionConnecting = true
        Task {
            do {
                try await state.client?.connectNotion()
            } catch {
                notionConnecting = false
                showToast("Notion connect failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func disconnectNotion() {
        Task {
            do {
                try await state.client?.disconnectNotion()
                await state.refreshIntegrations()
                showToast("Notion disconnected.")
            } catch {
                showToast("Disconnect failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func setupDriveFolder() {
        creatingFolder = true
        Task {
            defer { creatingFolder = false }
            do {
                guard let client = state.client else { return }
                gdriveFolder = try await client.createDriveFolder()
                showToast("Meeting Scribe folder is ready.")
            } catch {
                showToast("Folder setup failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func loadSavedFields() async {
        guard let config = try? await state.client?.getConfigRaw() else { return }
        func value(_ path: String...) -> String {
            var node: Any? = config
            for key in path { node = (node as? [String: Any])?[key] }
            return node as? String ?? ""
        }
        notionDB = value("outputs", "notion", "database_id")
        gdriveFolder = value("outputs", "gdrive", "folder_id")
        gdocsFolder = value("outputs", "gdocs", "folder_id")
        googleClientID = value("google", "client_id")
        let drive = (config["outputs"] as? [String: Any])?["gdrive"] as? [String: Any] ?? [:]
        driveSummary = drive["summary"] as? Bool ?? true
        driveTranscript = drive["transcript"] as? Bool ?? true
        driveRecording = drive["recording"] as? Bool ?? false
    }

    private func driveChoice(_ key: String, value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { enabled in
            value.wrappedValue = enabled
            save(["outputs": ["gdrive": [key: enabled]]])
        })
    }

    private func binding(for integ: IntegrationInfo) -> Binding<Bool> {
        Binding(
            get: {
                state.integrations?.outputs.first { $0.key == integ.key }?.enabled ?? false
            },
            set: { on in
                save(["outputs": [integ.key: ["enabled": on]]])
            })
    }

    private func save(_ patch: [String: Any]) {
        Task {
            do {
                try await state.client?.putConfig(patch)
                await state.refreshIntegrations()
                showToast("Saved.")
            } catch {
                showToast("Save failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func connectGoogle() {
        connecting = true
        Task {
            do {
                if !googleClientID.isEmpty {
                    try await state.client?.putConfig(
                        ["google": ["client_id": googleClientID,
                                    "client_secret": googleClientSecret]])
                }
                try await state.client?.connectGoogle()
                showToast("Finish signing in to Google in your browser.")
            } catch {
                connecting = false
                showToast("Google connect failed: \(error.localizedDescription)", isError: true)
            }
        }
    }
}

// MARK: - System Health

struct HealthSettings: View {
    @EnvironmentObject var state: AppState
    @State private var refreshing = false

    private var failedCount: Int {
        (state.daemonUp ? 0 : 1) + state.doctorChecks.filter { !$0.ok }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heroCard
                checksCard
            }
            .padding(22)
        }
        .task { await runChecks() }
    }

    private var heroCard: some View {
        let allGood = failedCount == 0
        return HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(allGood ? Theme.sageSoft : Theme.amberSoft)
                    .frame(width: 42, height: 42)
                Image(systemName: allGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(allGood ? Theme.sage : Theme.amber)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(allGood ? "All systems ready"
                     : "\(failedCount) \(failedCount == 1 ? "item needs" : "items need") attention")
                    .font(Theme.serifHeading(16))
                    .foregroundStyle(Theme.ink)
                Text(state.daemonUp
                     ? "Background service running (v\(state.status?.daemonVersion ?? "?"))"
                     : "Background service is not reachable")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSecondary)
            }

            Spacer()

            if !state.daemonUp {
                Button("Start Service") { state.startDaemon() }
                    .buttonStyle(EditorialPrimaryButtonStyle())
            } else {
                Button {
                    Task { await runChecks() }
                } label: {
                    HStack(spacing: 5) {
                        if refreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11))
                        }
                        Text("Re-check")
                    }
                }
                .buttonStyle(EditorialSecondaryButtonStyle())
                .disabled(refreshing)
            }
        }
        .padding(16)
        .editorialCard()
    }

    private var checksCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            healthRow(
                title: "Background Service",
                detail: state.daemonUp
                    ? "Connected to local scribed daemon (v\(state.status?.daemonVersion ?? "?"))"
                    : "Start the background service to record and transcribe meetings.",
                ok: state.daemonUp
            )
            ForEach(state.doctorChecks) { c in
                Divider().overlay(Theme.hairline)
                healthRow(title: friendlyName(c.key), detail: c.detail, ok: c.ok)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .editorialCard()
    }

    private func healthRow(title: String, detail: String, ok: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(ok ? Theme.sage : Theme.amber)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
                    .textSelection(.enabled)
            }
            Spacer()
        }
        .padding(.vertical, 10)
    }

    private func friendlyName(_ key: String) -> String {
        switch key.lowercased() {
        case "ffmpeg": return "Microphone Capture (ffmpeg)"
        case "syscap": return "System Audio Helper"
        case "screen_recording": return "Screen Recording Permission"
        case "microphone", "mic": return "Microphone Permission"
        case "whisper", "whisper_cli": return "Whisper Transcription"
        case "parakeet": return "Parakeet Live Engine"
        case "claude", "claude_cli", "anthropic", "llm": return "Summary Engine"
        case "notion": return "Notion Integration"
        case "google", "gdrive", "gdocs": return "Google Integration"
        default:
            return key.replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
        }
    }

    private func runChecks() async {
        refreshing = true
        defer { refreshing = false }
        await state.refreshStatus()
        await state.refreshDoctor()
    }
}
