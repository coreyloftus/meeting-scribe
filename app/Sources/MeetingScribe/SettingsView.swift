// Warm Editorial Settings: keyboard-navigable Destinations and System Health panes.
import AppKit
import SwiftUI

// MARK: - Window & keyboard routing helpers

/// Captures the Settings NSWindow so local key events only fire while Settings is key.
private struct SettingsWindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}

/// Bridges keystrokes from the Settings window monitor to the active pane.
@MainActor
private final class SettingsKeyRouter: ObservableObject {
    var onStep: ((_ delta: Int, _ wrap: Bool) -> Void)?
    var onActivate: (() -> Void)?
    var onAdjust: ((_ delta: Int) -> Void)?
    var onRefresh: (() -> Void)?
    var onCopy: (() -> Void)?
    var onExitTextEdit: (() -> Void)?
    var focusFirstOnNextPane = false
}

/// Finds the first AppKit subview matching `T` (used to open the native Picker menu via Space/Return).
private func firstSubview<T: NSView>(ofType type: T.Type, in root: NSView?) -> T? {
    guard let root else { return nil }
    if let match = root as? T { return match }
    for child in root.subviews {
        if let found = firstSubview(ofType: type, in: child) { return found }
    }
    return nil
}

private extension View {
    /// Warm Editorial focus ring for capsule buttons and links.
    func settingsCapsuleFocus(_ focused: Bool) -> some View {
        self.overlay(
            Capsule()
                .strokeBorder(Theme.vermilion, lineWidth: 2)
                .padding(-3)
                .opacity(focused ? 1 : 0)
        )
        .animation(.easeOut(duration: 0.12), value: focused)
    }

    /// Warm Editorial focus ring + soft tint for interactive settings rows.
    func settingsRowFocus(_ focused: Bool, cornerRadius: CGFloat = 8) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(focused ? Theme.vermilionSoft : Color.clear, in: shape)
            .overlay(shape.strokeBorder(focused ? Theme.vermilion : Color.clear, lineWidth: 1.5))
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

// MARK: - Settings root

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var router = SettingsKeyRouter()
    @State private var keyMonitor: Any?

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
                            router.focusFirstOnNextPane = false
                            withAnimation(.easeOut(duration: 0.14)) {
                                state.activeSettingsTab = item
                            }
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 12, weight: state.activeSettingsTab == item ? .semibold : .medium))
                                .foregroundStyle(state.activeSettingsTab == item ? Theme.ink : Theme.inkSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(state.activeSettingsTab == item ? Theme.elevated : Color.clear))
                                .shadow(color: state.activeSettingsTab == item ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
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
                switch state.activeSettingsTab {
                case .destinations:
                    IntegrationsSettings(router: router)
                case .health:
                    HealthSettings(router: router)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Theme.hairline)

            keyboardHintsBar
        }
        .background(Theme.canvas)
        .background(
            SettingsWindowAccessor { window in
                if let window, state.settingsWindow !== window {
                    state.settingsWindow = window
                }
            }
        )
        .frame(width: 560, height: 572)
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
    }

    private var keyboardHintsBar: some View {
        HStack(spacing: 14) {
            hintItem(["Tab", "↑↓"], "Navigate")
            hintItem(["Space"], "Toggle / Select")
            hintItem(["⌥←", "⌥→"], "Pane")
            Spacer()
            hintItem(["Esc"], "Close")
        }
        .padding(.horizontal, 20)
        .frame(height: 32)
        .background(Theme.sidebar)
    }

    private func hintItem(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { k in
                KbdCap(text: k)
            }
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.inkTertiary)
        }
    }

    private func switchTabByKeyboard(_ target: SettingsTab) {
        guard state.activeSettingsTab != target else { return }
        router.focusFirstOnNextPane = true
        withAnimation(.easeOut(duration: 0.14)) {
            state.activeSettingsTab = target
        }
    }

    private func stepTabByKeyboard(delta: Int) {
        let tabs = SettingsTab.allCases
        guard let idx = tabs.firstIndex(of: state.activeSettingsTab) else { return }
        let next = min(max(idx + delta, 0), tabs.count - 1)
        switchTabByKeyboard(tabs[next])
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let win = NSApp.keyWindow, let settingsWin = state.settingsWindow,
                  win === settingsWin else { return event }

            let isEditingText = win.firstResponder is NSText
            let nonShiftMods = event.modifierFlags.intersection([.command, .option, .control])

            // Tab / Shift-Tab traverses every control, including into and out of text fields.
            if event.keyCode == 48, nonShiftMods.isEmpty {
                let reverse = event.modifierFlags.contains(.shift)
                router.onStep?(reverse ? -1 : 1, true)
                return nil
            }

            // Esc leaves text editing first; otherwise closes Settings.
            if event.keyCode == 53, nonShiftMods.isEmpty {
                if isEditingText {
                    win.makeFirstResponder(nil)
                    router.onExitTextEdit?()
                } else {
                    win.performClose(nil)
                }
                return nil
            }

            // Let text fields handle all remaining keys while typing.
            if isEditingText { return event }

            // ⌥← / ⌥→ switches Settings panes.
            if nonShiftMods == .option {
                switch event.keyCode {
                case 123: // Left arrow
                    stepTabByKeyboard(delta: -1)
                    return nil
                case 124: // Right arrow
                    stepTabByKeyboard(delta: 1)
                    return nil
                default:
                    return event
                }
            }

            // ⌘1 / ⌘2 switches Settings panes directly.
            if nonShiftMods == .command {
                switch event.charactersIgnoringModifiers {
                case "1":
                    switchTabByKeyboard(.destinations)
                    return nil
                case "2":
                    switchTabByKeyboard(.health)
                    return nil
                default:
                    return event
                }
            }

            guard nonShiftMods.isEmpty else { return event }

            switch event.keyCode {
            case 125: // Down arrow
                router.onStep?(1, false)
                return nil
            case 126: // Up arrow
                router.onStep?(-1, false)
                return nil
            case 49, 36, 76: // Space, Return, Enter
                router.onActivate?()
                return nil
            case 124: // Right arrow
                router.onAdjust?(1)
                return nil
            case 123: // Left arrow
                router.onAdjust?(-1)
                return nil
            default:
                break
            }

            switch event.charactersIgnoringModifiers {
            case "j":
                router.onStep?(1, false)
                return nil
            case "k":
                router.onStep?(-1, false)
                return nil
            case "1":
                switchTabByKeyboard(.destinations)
                return nil
            case "2":
                switchTabByKeyboard(.health)
                return nil
            case "r":
                router.onRefresh?()
                return nil
            case "c":
                router.onCopy?()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - Destinations

private enum DestinationFocusItem: Hashable {
    case autoSave(String)
    case notionPrimaryAction
    case notionDatabase
    case notionRefreshDatabases
    case notionShareDatabase
    case notionAdvancedToggle
    case notionToken
    case notionDB
    case notionSaveManual
    case googlePrimaryAction
    case googleSetupFolder
    case driveSummary
    case driveTranscript
    case driveRecording
    case googleAdvancedToggle
    case gdriveFolder
    case gdocsFolder
    case googleSaveFolders
    case googleClientID
    case googleClientSecret
    case googleUseSharedClient
    case t3DefaultProjectChoose
    case t3DefaultProjectReset
    case t3AutoCategorize
    case t3NewFolder
    case t3FolderEdit(String)
    case t3FolderDelete(String)
    case calSyncAll
    case calSparkToggle
    case calAppleConnect
    case calGoogleAdd
    case calMicrosoftAdd
    case calMicrosoftAdvanced
    case calMicrosoftClientID
    case calMicrosoftSave
}

private enum DestinationTextField: Hashable {
    case notionToken
    case notionDB
    case gdriveFolder
    case gdocsFolder
    case googleClientID
    case googleClientSecret
    case microsoftClientID

    var focusItem: DestinationFocusItem {
        switch self {
        case .notionToken: return .notionToken
        case .notionDB: return .notionDB
        case .gdriveFolder: return .gdriveFolder
        case .gdocsFolder: return .gdocsFolder
        case .googleClientID: return .googleClientID
        case .googleClientSecret: return .googleClientSecret
        case .microsoftClientID: return .calMicrosoftClientID
        }
    }
}

private enum T3FolderSheetMode: Identifiable {
    case create
    case edit(MeetingFolder)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let f): return "edit-\(f.id)"
        }
    }
}

private struct IntegrationsSettings: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var router: SettingsKeyRouter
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
    @State private var showMicrosoftAdvanced = false
    @State private var microsoftClientID = ""
    @State private var googleCalConnecting = false
    @State private var microsoftCalConnecting = false
    @State private var t3DefaultProject = "~/.t3/scratch"
    @State private var t3FolderSheet: T3FolderSheetMode?
    @State private var folderToDelete: MeetingFolder?
    @State private var toast: (text: String, isError: Bool)?
    @State private var toastTask: Task<Void, Never>?
    @State private var focusedItem: DestinationFocusItem?
    @FocusState private var textFieldFocus: DestinationTextField?

    private var visibleItems: [DestinationFocusItem] {
        var items: [DestinationFocusItem] = []

        for integ in state.integrations?.outputs ?? [] {
            items.append(.autoSave(integ.key))
        }

        items.append(.t3AutoCategorize)
        items.append(.t3NewFolder)
        if !isDefaultScratchProject(t3DefaultProject) {
            items.append(.t3DefaultProjectReset)
        }
        items.append(.t3DefaultProjectChoose)
        for folder in state.folders {
            items.append(.t3FolderEdit(folder.id))
            items.append(.t3FolderDelete(folder.id))
        }

        items.append(.calSyncAll)
        if state.calendars?.spark.detected == true {
            items.append(.calSparkToggle)
        }
        if !state.calendarAuthorized {
            items.append(.calAppleConnect)
        }
        items.append(.calGoogleAdd)
        items.append(.calMicrosoftAdd)
        items.append(.calMicrosoftAdvanced)
        if showMicrosoftAdvanced {
            items.append(contentsOf: [.calMicrosoftClientID, .calMicrosoftSave])
        }

        let notion = state.integrations?.notion
        let notionConnected = notion?.connected == true
        if notion?.oauthAvailable == true {
            items.append(.notionPrimaryAction)
            if notionConnected && !notionConnecting {
                items.append(.notionDatabase)
                items.append(.notionRefreshDatabases)
                if !loadingDatabases && notionDatabases.isEmpty {
                    items.append(.notionShareDatabase)
                }
            }
            items.append(.notionAdvancedToggle)
            if showNotionAdvanced {
                items.append(contentsOf: [.notionToken, .notionDB, .notionSaveManual])
            }
        } else {
            items.append(contentsOf: [.notionToken, .notionDB, .notionSaveManual])
        }

        let googleConnected = state.integrations?.google.connected == true
        if !googleConnected || !gdriveFolder.isEmpty {
            items.append(.googlePrimaryAction)
        }
        if googleConnected {
            items.append(.googleSetupFolder)
        }
        items.append(contentsOf: [.driveSummary, .driveTranscript, .driveRecording, .googleAdvancedToggle])
        if showGoogleAdvanced {
            items.append(contentsOf: [.gdriveFolder, .gdocsFolder, .googleSaveFolders])
            if !googleConnected {
                items.append(contentsOf: [.googleClientID, .googleClientSecret, .googleUseSharedClient])
            }
        }
        return items
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        autoSaveCard
                        t3CodeCard
                        calendarsCard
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
            .onChange(of: focusedItem) { _, target in
                syncTextFieldFocus(for: target)
                if let target {
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: toast?.text)
        .onAppear {
            bindRouter()
            if router.focusFirstOnNextPane {
                router.focusFirstOnNextPane = false
                focusedItem = visibleItems.first
            }
        }
        .onChange(of: textFieldFocus) { _, field in
            if let field {
                focusedItem = field.focusItem
            }
        }
        .onChange(of: visibleItems) { _, items in
            if let current = focusedItem, !items.contains(current) {
                focusedItem = items.first
            }
        }
        .task {
            await state.refreshIntegrations()
            await state.refreshFolders()
            await state.refreshT3Projects()
            await state.refreshCalendars()
            await loadSavedFields()
        }
        .onChange(of: state.calendarsChanges) {
            if googleCalConnecting, let g = state.calendars?.google, !g.connecting {
                googleCalConnecting = false
                if let err = g.error, !err.isEmpty {
                    showToast("Google Calendar failed: \(err)", isError: true)
                } else {
                    showToast("Google Calendar connected.")
                }
            }
            if microsoftCalConnecting, let ms = state.calendars?.microsoft, !ms.connecting {
                microsoftCalConnecting = false
                if let err = ms.error, !err.isEmpty {
                    showToast("Microsoft Calendar failed: \(err)", isError: true)
                } else {
                    showToast("Microsoft Outlook Calendar connected.")
                }
            }
        }
        .sheet(item: $t3FolderSheet) { mode in
            switch mode {
            case .create:
                FolderEditorSheet(
                    heading: "New Folder",
                    confirmLabel: "Create",
                    t3Projects: state.t3Projects,
                    onCancel: { t3FolderSheet = nil },
                    onSave: { name, project in
                        t3FolderSheet = nil
                        state.createFolder(name: name, t3Project: project)
                    }
                )
            case .edit(let folder):
                FolderEditorSheet(
                    heading: "Edit Folder",
                    confirmLabel: "Save",
                    t3Projects: state.t3Projects,
                    initialName: folder.name,
                    initialProject: folder.t3Project ?? "",
                    onCancel: { t3FolderSheet = nil },
                    onSave: { name, project in
                        t3FolderSheet = nil
                        state.updateFolder(folder.id, name: name, t3Project: project)
                    }
                )
            }
        }
        .confirmationDialog(
            "Delete folder “\(folderToDelete?.name ?? "")”?",
            isPresented: Binding(
                get: { folderToDelete != nil },
                set: { if !$0 { folderToDelete = nil } }
            )
        ) {
            Button("Delete Folder", role: .destructive) {
                if let f = folderToDelete { state.deleteFolder(f.id) }
                folderToDelete = nil
            }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            Text("Meetings in this folder are kept and moved to Unfiled.")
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

    // MARK: Keyboard routing

    private func bindRouter() {
        router.onStep = { delta, wrap in stepFocus(delta: delta, wrap: wrap) }
        router.onActivate = { activateFocused() }
        router.onAdjust = { delta in adjustFocused(delta: delta) }
        router.onRefresh = {
            Task {
                await state.refreshIntegrations()
                if state.integrations?.notion.connected == true {
                    await loadNotionDatabases()
                }
                showToast("Refreshed destinations.")
            }
        }
        router.onCopy = nil
        router.onExitTextEdit = { textFieldFocus = nil }
    }

    private func stepFocus(delta: Int, wrap: Bool) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        guard let current = focusedItem, let idx = items.firstIndex(of: current) else {
            focusedItem = delta >= 0 ? items.first : items.last
            return
        }
        let next: Int
        if wrap {
            next = (idx + delta + items.count) % items.count
        } else {
            next = min(max(idx + delta, 0), items.count - 1)
        }
        focusedItem = items[next]
    }

    private func textField(for item: DestinationFocusItem?) -> DestinationTextField? {
        switch item {
        case .notionToken: return .notionToken
        case .notionDB: return .notionDB
        case .gdriveFolder: return .gdriveFolder
        case .gdocsFolder: return .gdocsFolder
        case .googleClientID: return .googleClientID
        case .googleClientSecret: return .googleClientSecret
        case .calMicrosoftClientID: return .microsoftClientID
        default: return nil
        }
    }

    private func syncTextFieldFocus(for item: DestinationFocusItem?) {
        let desired = textField(for: item)
        if textFieldFocus != desired {
            textFieldFocus = desired
        }
        if desired == nil, let win = state.settingsWindow, win.firstResponder is NSText {
            win.makeFirstResponder(nil)
        }
    }

    private func activateFocused() {
        guard let item = focusedItem ?? visibleItems.first else { return }
        focusedItem = item

        switch item {
        case .autoSave(let key):
            guard let integ = state.integrations?.outputs.first(where: { $0.key == key }) else { return }
            let b = binding(for: integ)
            b.wrappedValue.toggle()

        case .notionPrimaryAction:
            let connected = state.integrations?.notion.connected == true
            if connected {
                disconnectNotion()
            } else if notionConnecting {
                notionConnecting = false
            } else {
                connectNotion()
            }

        case .notionDatabase:
            if let popup = firstSubview(ofType: NSPopUpButton.self, in: state.settingsWindow?.contentView) {
                popup.performClick(nil)
            } else {
                cycleNotionDatabase(delta: 1)
            }

        case .notionRefreshDatabases:
            guard !loadingDatabases else { return }
            Task { await loadNotionDatabases() }

        case .notionShareDatabase:
            connectNotion()

        case .notionAdvancedToggle:
            withAnimation(.easeOut(duration: 0.16)) { showNotionAdvanced.toggle() }

        case .notionToken, .notionDB, .gdriveFolder, .gdocsFolder, .googleClientID, .googleClientSecret, .calMicrosoftClientID:
            textFieldFocus = textField(for: item)

        case .notionSaveManual:
            saveNotionManual()

        case .googlePrimaryAction:
            let connected = state.integrations?.google.connected == true
            if !connected {
                guard !connecting else { return }
                connectGoogle()
            } else if !gdriveFolder.isEmpty,
                      let url = URL(string: "https://drive.google.com/drive/folders/\(gdriveFolder)") {
                NSWorkspace.shared.open(url)
            }

        case .googleSetupFolder:
            guard !creatingFolder else { return }
            setupDriveFolder()

        case .driveSummary:
            let b = driveChoice("summary", value: $driveSummary)
            b.wrappedValue.toggle()

        case .driveTranscript:
            let b = driveChoice("transcript", value: $driveTranscript)
            b.wrappedValue.toggle()

        case .driveRecording:
            let b = driveChoice("recording", value: $driveRecording)
            b.wrappedValue.toggle()

        case .googleAdvancedToggle:
            withAnimation(.easeOut(duration: 0.16)) { showGoogleAdvanced.toggle() }

        case .googleSaveFolders:
            saveFolderIDs()

        case .googleUseSharedClient:
            resetGoogleClient()

        case .t3DefaultProjectChoose:
            chooseT3DefaultProject()

        case .t3DefaultProjectReset:
            resetT3DefaultProject()

        case .t3AutoCategorize:
            state.showAutoCategorizeSheet = true
            state.openMainWindow?()

        case .t3NewFolder:
            Task { await state.refreshT3Projects() }
            t3FolderSheet = .create

        case .t3FolderEdit(let id):
            if let f = state.folders.first(where: { $0.id == id }) {
                t3FolderSheet = .edit(f)
            }

        case .t3FolderDelete(let id):
            if let f = state.folders.first(where: { $0.id == id }) {
                folderToDelete = f
            }

        case .calSyncAll:
            syncAllCalendars()

        case .calSparkToggle:
            let cur = state.calendars?.spark.enabled ?? true
            setSparkCalendar(enabled: !cur)

        case .calAppleConnect:
            state.connectCalendar()

        case .calGoogleAdd:
            connectGoogleCalendar()

        case .calMicrosoftAdd:
            connectMicrosoftCalendar()

        case .calMicrosoftAdvanced:
            withAnimation(.easeOut(duration: 0.16)) { showMicrosoftAdvanced.toggle() }

        case .calMicrosoftSave:
            saveMicrosoftClientID()
        }
    }

    private func adjustFocused(delta: Int) {
        guard let item = focusedItem else { return }
        switch item {
        case .autoSave(let key):
            guard let integ = state.integrations?.outputs.first(where: { $0.key == key }) else { return }
            let b = binding(for: integ)
            let desired = delta > 0
            if b.wrappedValue != desired { b.wrappedValue = desired }

        case .driveSummary:
            let b = driveChoice("summary", value: $driveSummary)
            let desired = delta > 0
            if b.wrappedValue != desired { b.wrappedValue = desired }

        case .driveTranscript:
            let b = driveChoice("transcript", value: $driveTranscript)
            let desired = delta > 0
            if b.wrappedValue != desired { b.wrappedValue = desired }

        case .driveRecording:
            let b = driveChoice("recording", value: $driveRecording)
            let desired = delta > 0
            if b.wrappedValue != desired { b.wrappedValue = desired }

        case .notionAdvancedToggle:
            withAnimation(.easeOut(duration: 0.16)) { showNotionAdvanced = delta > 0 }

        case .googleAdvancedToggle:
            withAnimation(.easeOut(duration: 0.16)) { showGoogleAdvanced = delta > 0 }

        case .calMicrosoftAdvanced:
            withAnimation(.easeOut(duration: 0.16)) { showMicrosoftAdvanced = delta > 0 }

        case .calSparkToggle:
            setSparkCalendar(enabled: delta > 0)

        case .notionDatabase:
            cycleNotionDatabase(delta: delta)

        default:
            break
        }
    }

    private func cycleNotionDatabase(delta: Int) {
        guard !notionDatabases.isEmpty else { return }
        let currentID = selectedNotionDatabase?.id
        let nextIdx: Int
        if let currentID, let idx = notionDatabases.firstIndex(where: { $0.id == currentID }) {
            nextIdx = (idx + delta + notionDatabases.count) % notionDatabases.count
        } else {
            nextIdx = delta >= 0 ? 0 : notionDatabases.count - 1
        }
        notionDatabaseBinding.wrappedValue = notionDatabases[nextIdx].id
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

            VStack(spacing: 2) {
                let outputs = state.integrations?.outputs ?? []
                ForEach(Array(outputs.enumerated()), id: \.element.id) { idx, integ in
                    let item = DestinationFocusItem.autoSave(integ.key)
                    if idx > 0 { Divider().overlay(Theme.hairline) }
                    HStack(spacing: 10) {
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
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { focusedItem = item }

                        Toggle("", isOn: binding(for: integ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .settingsRowFocus(focusedItem == item)
                    .padding(.horizontal, -8)
                    .id(item)
                }
            }
        }
        .padding(16)
        .editorialCard()
    }

    // MARK: T3 Code & Folders card

    private var t3CodeCard: some View {
        let available = state.integrations?.t3code?.available == true
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                serviceIcon(for: "t3code")
                VStack(alignment: .leading, spacing: 2) {
                    Text("T3 Code & Folders")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    statusBadge(available ? "CLI ready" : "CLI not found", ok: available)
                }
                Spacer()
                Button {
                    state.showAutoCategorizeSheet = true
                    state.openMainWindow?()
                } label: {
                    Image(systemName: "sparkles")
                }
                .buttonStyle(EditorialIconButtonStyle(tint: Theme.vermilion))
                .disabled(state.unfiledDoneCount == 0)
                .settingsCapsuleFocus(focusedItem == .t3AutoCategorize)
                .id(DestinationFocusItem.t3AutoCategorize)
                .accessibilityLabel("Auto-Categorize Unfiled Meetings")
                .help("Auto-categorize unfiled meetings into folders")

                Button {
                    Task { await state.refreshT3Projects() }
                    t3FolderSheet = .create
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(EditorialIconButtonStyle())
                .settingsCapsuleFocus(focusedItem == .t3NewFolder)
                .id(DestinationFocusItem.t3NewFolder)
                .accessibilityLabel("New Folder")
                .help("Create a new folder")
            }

            Divider().overlay(Theme.hairline)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Default project")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Text(isDefaultScratchProject(t3DefaultProject)
                         ? "No project (Scratch) — used when a meeting has no folder mapping."
                         : "\(state.t3ProjectDisplayName(for: t3DefaultProject)) · \(abbreviateHomePath(t3DefaultProject))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if !isDefaultScratchProject(t3DefaultProject) {
                    Button {
                        resetT3DefaultProject()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .settingsCapsuleFocus(focusedItem == .t3DefaultProjectReset)
                    .id(DestinationFocusItem.t3DefaultProjectReset)
                    .accessibilityLabel("Reset Default Project")
                    .help("Reset to Scratch (No project)")
                }
                if !state.t3Projects.isEmpty {
                    Menu {
                        Button("No project (Scratch)") { resetT3DefaultProject() }
                        Divider()
                        ForEach(state.t3Projects.filter { !$0.isScratch }) { proj in
                            Button {
                                t3DefaultProject = proj.workspaceRoot
                                save(["t3code": ["default_project": proj.workspaceRoot]])
                            } label: {
                                if t3DefaultProject == proj.workspaceRoot {
                                    Label(proj.title, systemImage: "checkmark")
                                } else {
                                    Text(proj.title)
                                }
                            }
                        }
                        Divider()
                        Button("Choose Folder…") { chooseT3DefaultProject() }
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(width: 28, height: 26)
                            .background(Theme.elevated, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .settingsCapsuleFocus(focusedItem == .t3DefaultProjectChoose)
                    .id(DestinationFocusItem.t3DefaultProjectChoose)
                    .help("Choose default T3 Code project")
                } else {
                    Button {
                        chooseT3DefaultProject()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .settingsCapsuleFocus(focusedItem == .t3DefaultProjectChoose)
                    .id(DestinationFocusItem.t3DefaultProjectChoose)
                    .help("Choose default T3 Code project folder")
                }
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Meeting folders")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)

                if state.folders.isEmpty {
                    Text("Create folders to group meetings by project or topic, and map each folder to a T3 Code project directory.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                        .padding(.vertical, 2)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(state.folders.enumerated()), id: \.element.id) { idx, folder in
                            if idx > 0 { Divider().overlay(Theme.hairline) }
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.vermilion)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(folder.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Theme.ink)
                                        if let count = folder.meetingCount, count > 0 {
                                            Text("\(count)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(Theme.inkTertiary)
                                        }
                                    }
                                    Text(folder.t3Project.map { "→ \($0)" } ?? "→ Default project (\(shortProjectName(t3DefaultProject)))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Theme.inkSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button {
                                    Task { await state.refreshT3Projects() }
                                    t3FolderSheet = .edit(folder)
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.inkSecondary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .settingsRowFocus(focusedItem == .t3FolderEdit(folder.id), cornerRadius: 6)
                                .help("Edit folder")
                                .id(DestinationFocusItem.t3FolderEdit(folder.id))
                                Button {
                                    folderToDelete = folder
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.inkTertiary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .settingsRowFocus(focusedItem == .t3FolderDelete(folder.id), cornerRadius: 6)
                                .help("Delete folder")
                                .id(DestinationFocusItem.t3FolderDelete(folder.id))
                            }
                            .padding(.vertical, 5)
                            .contextMenu {
                                Button("Edit Folder…") {
                                    Task { await state.refreshT3Projects() }
                                    t3FolderSheet = .edit(folder)
                                }
                                Divider()
                                Button("Delete Folder…", role: .destructive) { folderToDelete = folder }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .editorialCard()
    }

    // MARK: Calendars card

    private var activeCalendarSourcesCount: Int {
        var n = 0
        if let s = state.calendars?.spark, s.detected && s.enabled { n += 1 }
        if state.calendarAuthorized { n += 1 }
        n += state.calendars?.google.accounts.count ?? 0
        n += state.calendars?.microsoft.accounts.count ?? 0
        return n
    }

    private var calendarsCard: some View {
        let spark = state.calendars?.spark
        let google = state.calendars?.google
        let ms = state.calendars?.microsoft
        let activeCount = activeCalendarSourcesCount

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                serviceIcon(for: "calendars")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Calendars")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    statusBadge(
                        activeCount > 0
                            ? "\(activeCount) \(activeCount == 1 ? "source" : "sources") active"
                            : "No calendars connected",
                        ok: activeCount > 0
                    )
                }
                Spacer()
                Button {
                    syncAllCalendars()
                } label: {
                    if state.scanningRecommendations {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(EditorialIconButtonStyle())
                .disabled(state.scanningRecommendations || activeCount == 0)
                .settingsCapsuleFocus(focusedItem == .calSyncAll)
                .id(DestinationFocusItem.calSyncAll)
                .accessibilityLabel("Sync Calendars")
                .help("Sync calendars and refresh folder suggestions")
            }

            Text("Calendar titles and regular attendees help Meeting Scribe recommend the right folder for each recording.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.inkSecondary)

            Divider().overlay(Theme.hairline)

            // 1. Spark Desktop (local read-only cache)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spark Desktop")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    if let spark, spark.detected {
                        Text("\(spark.calendarCount) calendars across \(spark.accountCount) \(spark.accountCount == 1 ? "account" : "accounts") · local read-only")
                            .font(.system(size: 11))
                            .foregroundStyle(spark.enabled ? Theme.sage : Theme.inkTertiary)
                    } else {
                        Text("Not detected on this Mac")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
                Spacer()
                if let spark, spark.detected {
                    Toggle("", isOn: Binding(
                        get: { spark.enabled },
                        set: { setSparkCalendar(enabled: $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .settingsRowFocus(focusedItem == .calSparkToggle)
            .padding(.horizontal, -8)
            .id(DestinationFocusItem.calSparkToggle)

            Divider().overlay(Theme.hairline)

            // 2. Apple Calendar (EventKit — reads all macOS Internet Accounts)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Calendar")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Text(state.calendarAuthorized
                         ? "Connected · reads iCloud, Google, Exchange & CalDAV accounts in macOS"
                         : "Reads calendars synced in macOS System Settings")
                        .font(.system(size: 11))
                        .foregroundStyle(state.calendarAuthorized ? Theme.sage : Theme.inkTertiary)
                }
                Spacer()
                if state.calendarAuthorized {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.sage)
                        .help("Apple Calendar connected")
                } else {
                    Button {
                        state.connectCalendar()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .settingsCapsuleFocus(focusedItem == .calAppleConnect)
                    .id(DestinationFocusItem.calAppleConnect)
                    .accessibilityLabel("Connect Apple Calendar")
                    .help("Connect Apple Calendar")
                }
            }

            Divider().overlay(Theme.hairline)

            // 3. Google Calendar (multi-account OAuth)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Google Calendar")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text(google?.accounts.isEmpty == false
                             ? "Connected · read-only calendar access"
                             : "Sign in with one or more Google accounts")
                            .font(.system(size: 11))
                            .foregroundStyle(google?.accounts.isEmpty == false ? Theme.sage : Theme.inkTertiary)
                    }
                    Spacer()
                    Button {
                        connectGoogleCalendar()
                    } label: {
                        if googleCalConnecting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .disabled(googleCalConnecting || google?.clientConfigured == false)
                    .settingsCapsuleFocus(focusedItem == .calGoogleAdd)
                    .id(DestinationFocusItem.calGoogleAdd)
                    .accessibilityLabel("Add Google Calendar Account")
                    .help(googleCalConnecting ? "Waiting for browser sign-in…" : "Add Google Calendar account")
                }

                if let accounts = google?.accounts, !accounts.isEmpty {
                    ForEach(accounts) { acc in
                        calendarAccountRow(acc.email) {
                            disconnectGoogleCalendar(acc.id)
                        }
                    }
                }
            }

            Divider().overlay(Theme.hairline)

            // 4. Microsoft Outlook / Microsoft 365 (PKCE OAuth + Graph API)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microsoft Outlook / 365")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text(ms?.accounts.isEmpty == false
                             ? "Connected · read-only Outlook / 365 calendars"
                             : (ms?.clientConfigured == true
                                ? "Sign in with a Microsoft 365 or Outlook.com account"
                                : "Add a Microsoft Azure App Client ID below to connect"))
                            .font(.system(size: 11))
                            .foregroundStyle(ms?.accounts.isEmpty == false ? Theme.sage : Theme.inkTertiary)
                    }
                    Spacer()
                    Button {
                        connectMicrosoftCalendar()
                    } label: {
                        if microsoftCalConnecting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .disabled(microsoftCalConnecting || ms?.clientConfigured != true)
                    .settingsCapsuleFocus(focusedItem == .calMicrosoftAdd)
                    .id(DestinationFocusItem.calMicrosoftAdd)
                    .accessibilityLabel("Add Microsoft Outlook Account")
                    .help(microsoftCalConnecting ? "Waiting for browser sign-in…"
                                                 : (ms?.clientConfigured == true
                                                    ? "Add Microsoft Outlook account"
                                                    : "Add a Microsoft Client ID below first"))
                }

                if let accounts = ms?.accounts, !accounts.isEmpty {
                    ForEach(accounts) { acc in
                        calendarAccountRow(acc.email) {
                            disconnectMicrosoftCalendar(acc.id)
                        }
                    }
                }

                advancedDisclosure(
                    "Microsoft OAuth app settings",
                    isExpanded: $showMicrosoftAdvanced,
                    focusItem: .calMicrosoftAdvanced
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        editorialField("Azure Application (Client) ID", isFocused: focusedItem == .calMicrosoftClientID) {
                            TextField("Public client ID with http://localhost redirect", text: $microsoftClientID)
                                .focused($textFieldFocus, equals: .microsoftClientID)
                                .onSubmit { saveMicrosoftClientID() }
                        }
                        .id(DestinationFocusItem.calMicrosoftClientID)

                        HStack {
                            Text("Needs Microsoft Graph Calendars.Read (delegated, public client).")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.inkTertiary)
                            Spacer()
                            Button("Save Client ID") { saveMicrosoftClientID() }
                                .buttonStyle(EditorialSecondaryButtonStyle())
                                .settingsCapsuleFocus(focusedItem == .calMicrosoftSave)
                                .id(DestinationFocusItem.calMicrosoftSave)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .editorialCard()
    }

    private func calendarAccountRow(_ email: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.sage)
                .frame(width: 6, height: 6)
            Text(email)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer()
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("Remove \(email)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contextMenu {
            Button("Copy Email") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(email, forType: .string)
            }
            Divider()
            Button("Remove Account", role: .destructive) { onRemove() }
        }
    }

    // MARK: Notion card

    private var notionCard: some View {
        let notion = state.integrations?.notion
        let connected = notion?.connected == true
        let rawWorkspace = notion?.workspaceName ?? ""
        let workspace = rawWorkspace.isEmpty ? "Notion" : rawWorkspace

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
                    Group {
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
                    .settingsCapsuleFocus(focusedItem == .notionPrimaryAction)
                    .id(DestinationFocusItem.notionPrimaryAction)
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
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .settingsRowFocus(focusedItem == .notionDatabase)
                        .padding(.leading, -8)
                        .contentShape(Rectangle())
                        .onTapGesture { focusedItem = .notionDatabase }
                        .id(DestinationFocusItem.notionDatabase)

                        Button {
                            Task { await loadNotionDatabases() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.inkSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingDatabases)
                        .settingsRowFocus(focusedItem == .notionRefreshDatabases, cornerRadius: 6)
                        .help("Refresh databases")
                        .id(DestinationFocusItem.notionRefreshDatabases)
                    }

                    if !loadingDatabases && notionDatabases.isEmpty {
                        HStack(spacing: 8) {
                            Text("No databases shared yet.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.inkSecondary)
                            Spacer()
                            Button("Share a database") { connectNotion() }
                                .buttonStyle(EditorialSecondaryButtonStyle())
                                .settingsCapsuleFocus(focusedItem == .notionShareDatabase)
                                .id(DestinationFocusItem.notionShareDatabase)
                        }
                        .padding(10)
                        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if let db = selectedNotionDatabase, db.dateProperty.isEmpty {
                        Text("This database has no date column — notes will be filed without a date.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }

                advancedDisclosure(
                    "Advanced: manual integration token",
                    isExpanded: $showNotionAdvanced,
                    focusItem: .notionAdvancedToggle
                ) {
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
            editorialField("Integration token", isFocused: focusedItem == .notionToken) {
                SecureField("Leave blank to keep saved token", text: $notionToken)
                    .focused($textFieldFocus, equals: .notionToken)
                    .onSubmit { saveNotionManual() }
            }
            .id(DestinationFocusItem.notionToken)

            editorialField("Database ID", isFocused: focusedItem == .notionDB) {
                TextField("32-character Notion database ID", text: $notionDB)
                    .focused($textFieldFocus, equals: .notionDB)
                    .onSubmit { saveNotionManual() }
            }
            .id(DestinationFocusItem.notionDB)

            HStack {
                Spacer()
                Button("Save Notion Settings") { saveNotionManual() }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .settingsCapsuleFocus(focusedItem == .notionSaveManual)
                    .id(DestinationFocusItem.notionSaveManual)
            }
        }
        .padding(.top, 6)
    }

    // MARK: Google card

    private var googleCard: some View {
        let google = state.integrations?.google
        let connected = google?.connected == true
        let expired = google?.needsReconnect == true

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                serviceIcon(for: "gdrive")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Docs & Drive")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    statusBadge(connected ? "Connected" : expired ? "Sign-in expired" : "Not connected", ok: connected)
                }
                Spacer()
                if !connected {
                    Button(connecting ? "Waiting for browser…" : expired ? "Reconnect Google" : "Connect Google") {
                        connectGoogle()
                    }
                    .buttonStyle(EditorialPrimaryButtonStyle())
                    .disabled(connecting)
                    .settingsCapsuleFocus(focusedItem == .googlePrimaryAction)
                    .id(DestinationFocusItem.googlePrimaryAction)
                } else if !gdriveFolder.isEmpty,
                          let url = URL(string: "https://drive.google.com/drive/folders/\(gdriveFolder)") {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(width: 28, height: 26)
                            .background(Theme.elevatedMuted, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                    }
                    .settingsCapsuleFocus(focusedItem == .googlePrimaryAction)
                    .id(DestinationFocusItem.googlePrimaryAction)
                    .help("Open Meeting Scribe folder in Google Drive")
                }
            }

            if expired {
                Text("Uploads are paused. Reconnect and Meeting Scribe will retry the ones that failed.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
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
                    .settingsCapsuleFocus(focusedItem == .googleSetupFolder)
                    .id(DestinationFocusItem.googleSetupFolder)
                }
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Files to upload to Drive")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(.bottom, 4)
                driveToggleRow("Meeting summary", subtitle: "Formatted markdown notes",
                               isOn: driveChoice("summary", value: $driveSummary),
                               focusItem: .driveSummary)
                driveToggleRow("Full transcript", subtitle: "Speaker-labeled conversation text",
                               isOn: driveChoice("transcript", value: $driveTranscript),
                               focusItem: .driveTranscript)
                driveToggleRow("Audio recording (FLAC)", subtitle: "Separate mic and system audio tracks",
                               isOn: driveChoice("recording", value: $driveRecording),
                               focusItem: .driveRecording)
            }

            advancedDisclosure(
                "Advanced: folder IDs & OAuth client",
                isExpanded: $showGoogleAdvanced,
                focusItem: .googleAdvancedToggle
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    editorialField("Drive folder ID", isFocused: focusedItem == .gdriveFolder) {
                        TextField("Empty = My Drive root", text: $gdriveFolder)
                            .focused($textFieldFocus, equals: .gdriveFolder)
                            .onSubmit { saveFolderIDs() }
                    }
                    .id(DestinationFocusItem.gdriveFolder)

                    editorialField("Docs folder ID", isFocused: focusedItem == .gdocsFolder) {
                        TextField("Empty = My Drive root", text: $gdocsFolder)
                            .focused($textFieldFocus, equals: .gdocsFolder)
                            .onSubmit { saveFolderIDs() }
                    }
                    .id(DestinationFocusItem.gdocsFolder)

                    HStack {
                        Spacer()
                        Button("Save Folder IDs") { saveFolderIDs() }
                            .buttonStyle(EditorialSecondaryButtonStyle())
                            .settingsCapsuleFocus(focusedItem == .googleSaveFolders)
                            .id(DestinationFocusItem.googleSaveFolders)
                    }

                    if !connected {
                        Divider().overlay(Theme.hairline)
                        editorialField("OAuth client ID", isFocused: focusedItem == .googleClientID) {
                            TextField("Desktop app client ID", text: $googleClientID)
                                .focused($textFieldFocus, equals: .googleClientID)
                        }
                        .id(DestinationFocusItem.googleClientID)

                        editorialField("OAuth client secret", isFocused: focusedItem == .googleClientSecret) {
                            SecureField("Client secret", text: $googleClientSecret)
                                .focused($textFieldFocus, equals: .googleClientSecret)
                        }
                        .id(DestinationFocusItem.googleClientSecret)

                        HStack {
                            Text("Env overrides must be cleared separately.")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.inkTertiary)
                            Spacer()
                            Button("Use Shared Client") { resetGoogleClient() }
                                .buttonStyle(EditorialSecondaryButtonStyle())
                                .settingsCapsuleFocus(focusedItem == .googleUseSharedClient)
                                .id(DestinationFocusItem.googleUseSharedClient)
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

    private func driveToggleRow(
        _ title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        focusItem: DestinationFocusItem
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { focusedItem = focusItem }

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .settingsRowFocus(focusedItem == focusItem)
        .padding(.horizontal, -8)
        .id(focusItem)
    }

    private func serviceIcon(for key: String) -> some View {
        let (symbol, tint): (String, Color) = {
            switch key {
            case "markdown": return ("doc.text", Theme.inkSecondary)
            case "notion": return ("book.pages", Theme.ink)
            case "gdocs": return ("doc.richtext", Color(nsColor: .systemBlue))
            case "gdrive": return ("externaldrive.badge.icloud", Theme.sage)
            case "t3code": return ("sparkles", Theme.vermilion)
            case "calendars": return ("calendar", Theme.vermilion)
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

    private func editorialField<Field: View>(
        _ label: String,
        isFocused: Bool,
        @ViewBuilder field: () -> Field
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isFocused ? Theme.vermilion : Theme.inkSecondary)
            field()
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isFocused ? Theme.vermilion : Theme.hairline, lineWidth: isFocused ? 1.5 : 1)
                )
        }
    }

    private func advancedDisclosure<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        focusItem: DestinationFocusItem,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(Theme.hairline)
            Button {
                focusedItem = focusItem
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
                .foregroundStyle(focusedItem == focusItem ? Theme.ink : Theme.inkTertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsRowFocus(focusedItem == focusItem, cornerRadius: 7)
            .padding(.horizontal, -8)
            .id(focusItem)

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

    private func saveNotionManual() {
        var notion: [String: Any] = ["database_id": notionDB]
        if !notionToken.isEmpty { notion["token"] = notionToken }
        save(["outputs": ["notion": notion]])
    }

    private func saveFolderIDs() {
        save(["outputs": ["gdrive": ["folder_id": gdriveFolder],
                          "gdocs": ["folder_id": gdocsFolder]]])
    }

    private func resetGoogleClient() {
        googleClientID = ""
        googleClientSecret = ""
        save(["google": ["client_id": NSNull(), "client_secret": NSNull()]])
    }

    private func isDefaultScratchProject(_ path: String) -> Bool {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty || p == "~/.t3/scratch" || p.hasSuffix("/.t3/scratch")
    }

    private func chooseT3DefaultProject() {
        guard let path = pickDirectoryPath(title: "Choose Default T3 Code Project", initialPath: t3DefaultProject) else {
            return
        }
        t3DefaultProject = path
        save(["t3code": ["default_project": path]])
    }

    private func resetT3DefaultProject() {
        t3DefaultProject = "~/.t3/scratch"
        save(["t3code": ["default_project": "~/.t3/scratch"]])
    }

    private func setSparkCalendar(enabled: Bool) {
        Task {
            do {
                state.calendars = try await state.client?.setSparkCalendar(enabled: enabled)
                showToast(enabled ? "Spark Desktop calendar enabled." : "Spark Desktop calendar disabled.")
            } catch {
                showToast("Could not update Spark setting: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func connectGoogleCalendar() {
        googleCalConnecting = true
        Task {
            do {
                try await state.client?.connectGoogleCalendar()
                showToast("Finish signing in to Google Calendar in your browser.")
            } catch {
                googleCalConnecting = false
                showToast("Google Calendar failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func disconnectGoogleCalendar(_ accountID: String) {
        Task {
            do {
                try await state.client?.disconnectGoogleCalendar(accountID)
                await state.refreshCalendars()
                showToast("Removed Google Calendar account.")
            } catch {
                showToast("Remove failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func connectMicrosoftCalendar() {
        microsoftCalConnecting = true
        Task {
            do {
                try await state.client?.connectMicrosoftCalendar()
                showToast("Finish signing in to Microsoft Outlook in your browser.")
            } catch {
                microsoftCalConnecting = false
                showToast("Microsoft Calendar failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func disconnectMicrosoftCalendar(_ accountID: String) {
        Task {
            do {
                try await state.client?.disconnectMicrosoftCalendar(accountID)
                await state.refreshCalendars()
                showToast("Removed Microsoft Calendar account.")
            } catch {
                showToast("Remove failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func saveMicrosoftClientID() {
        let trimmed = microsoftClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await state.client?.putConfig(["calendars": ["microsoft": ["client_id": trimmed]]])
                await state.refreshCalendars()
                showToast("Saved Microsoft Client ID.")
            } catch {
                showToast("Save failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func syncAllCalendars() {
        Task {
            await state.scanUnfiledRecommendations()
            showToast("Synced calendars and refreshed suggestions.")
        }
    }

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
        let savedT3Default = value("t3code", "default_project")
        t3DefaultProject = savedT3Default.isEmpty ? "~/.t3/scratch" : savedT3Default
        microsoftClientID = value("calendars", "microsoft", "client_id")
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

private enum HealthFocusItem: Hashable {
    case primaryAction
    case backgroundService
    case check(String)
}

private struct HealthSettings: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var router: SettingsKeyRouter
    @State private var refreshing = false
    @State private var focusedItem: HealthFocusItem?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    private var failedCount: Int {
        (state.daemonUp ? 0 : 1) + state.doctorChecks.filter { !$0.ok }.count
    }

    private var visibleItems: [HealthFocusItem] {
        var items: [HealthFocusItem] = [.primaryAction, .backgroundService]
        items.append(contentsOf: state.doctorChecks.map { .check($0.key) })
        return items
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        heroCard
                        checksCard
                    }
                    .padding(22)
                    .padding(.bottom, toast == nil ? 0 : 40)
                }

                if let toast {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.sage)
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.hudText)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.hudBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onChange(of: focusedItem) { _, target in
                if let target {
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: toast)
        .onAppear {
            bindRouter()
            if router.focusFirstOnNextPane {
                router.focusFirstOnNextPane = false
                focusedItem = visibleItems.first
            }
        }
        .onChange(of: visibleItems) { _, items in
            if let current = focusedItem, !items.contains(current) {
                focusedItem = items.first
            }
        }
        .task { await runChecks() }
    }

    private func bindRouter() {
        router.onStep = { delta, wrap in stepFocus(delta: delta, wrap: wrap) }
        router.onActivate = { activateFocused() }
        router.onAdjust = nil
        router.onRefresh = { triggerPrimaryAction() }
        router.onCopy = { copyFocusedRow() }
        router.onExitTextEdit = nil
    }

    private func stepFocus(delta: Int, wrap: Bool) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        guard let current = focusedItem, let idx = items.firstIndex(of: current) else {
            focusedItem = delta >= 0 ? items.first : items.last
            return
        }
        let next = wrap
            ? (idx + delta + items.count) % items.count
            : min(max(idx + delta, 0), items.count - 1)
        focusedItem = items[next]
    }

    private func triggerPrimaryAction() {
        if !state.daemonUp {
            state.startDaemon()
        } else if !refreshing {
            Task { await runChecks() }
        }
    }

    private func activateFocused() {
        guard let item = focusedItem ?? visibleItems.first else { return }
        focusedItem = item
        switch item {
        case .primaryAction:
            triggerPrimaryAction()
        case .backgroundService, .check:
            copyFocusedRow()
        }
    }

    private func copyFocusedRow() {
        guard let item = focusedItem else { return }
        switch item {
        case .primaryAction:
            return
        case .backgroundService:
            let detail = backgroundServiceDetail
            copyHealthDetail("Background Service", detail: detail)
        case .check(let key):
            guard let check = state.doctorChecks.first(where: { $0.key == key }) else { return }
            copyHealthDetail(friendlyName(check.key), detail: check.detail)
        }
    }

    private func copyHealthDetail(_ title: String, detail: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(title): \(detail)", forType: .string)
        toastTask?.cancel()
        toast = "Copied \(title)"
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    private var backgroundServiceDetail: String {
        state.daemonUp
            ? "Connected to local scribed daemon (v\(state.status?.daemonVersion ?? "?"))"
            : "Start the background service to record and transcribe meetings."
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

            Group {
                if !state.daemonUp {
                    Button("Start Service") { state.startDaemon() }
                        .buttonStyle(EditorialPrimaryButtonStyle())
                } else {
                    Button {
                        Task { await runChecks() }
                    } label: {
                        if refreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .disabled(refreshing)
                    .accessibilityLabel("Re-check System Health")
                    .help("Re-run system health checks · R")
                }
            }
            .settingsCapsuleFocus(focusedItem == .primaryAction)
            .id(HealthFocusItem.primaryAction)
        }
        .padding(16)
        .editorialCard()
    }

    private var checksCard: some View {
        VStack(alignment: .leading, spacing: 2) {
            healthRow(
                title: "Background Service",
                detail: backgroundServiceDetail,
                ok: state.daemonUp,
                focusItem: .backgroundService
            )
            ForEach(state.doctorChecks) { c in
                Divider().overlay(Theme.hairline)
                healthRow(
                    title: friendlyName(c.key),
                    detail: c.detail,
                    ok: c.ok,
                    focusItem: .check(c.key)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .editorialCard()
    }

    private func healthRow(
        title: String,
        detail: String,
        ok: Bool,
        focusItem: HealthFocusItem
    ) -> some View {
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
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .settingsRowFocus(focusedItem == focusItem)
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .onTapGesture { focusedItem = focusItem }
        .contextMenu {
            Button("Copy Diagnostic Detail") {
                copyHealthDetail(title, detail: detail)
            }
        }
        .id(focusItem)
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
