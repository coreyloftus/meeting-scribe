// Main window: Warm Editorial sidebar, tabbed detail canvas, and calm live recording view.
import AppKit
import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var state: AppState
    @State private var keyMonitor: Any?
    @State private var paletteIndex = 0
    @State private var paletteRunNonce = 0

    var body: some View {
        ZStack {
            NavigationSplitView {
                MeetingListView()
                    .navigationSplitViewColumnWidth(min: 245, ideal: 276, max: 340)
            } detail: {
                Group {
                    if state.isRecording && (state.selectedMeetingID == nil
                                             || state.selectedMeetingID == state.recordingMeetingID) {
                        LiveRecordingView()
                    } else if state.detail != nil {
                        MeetingDetailView()
                    } else {
                        EmptyMeetingState()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
            }

            if state.showCommandPalette {
                CommandPaletteOverlay(selectedIndex: $paletteIndex, runNonce: $paletteRunNonce)
                    .transition(.opacity)
                    .zIndex(20)
            }

            if state.showShortcutsHelp {
                ShortcutsHelpOverlay()
                    .transition(.opacity)
                    .zIndex(25)
            }

            if let toast = state.toastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 7) {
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
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
                    .padding(.bottom, 22)
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(30)
            }
        }
        .animation(.easeOut(duration: 0.14), value: state.showCommandPalette)
        .animation(.easeOut(duration: 0.14), value: state.showShortcutsHelp)
        .animation(.easeOut(duration: 0.16), value: state.toastMessage)
        .toolbar { TopBar() }
        .alert("Error", isPresented: .init(
            get: { state.lastError != nil },
            set: { if !$0 { state.lastError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.lastError ?? "")
        }
        .onChange(of: state.selectedMeetingID) {
            Task { await state.refreshDetail() }
        }
        .onChange(of: state.showCommandPalette) { _, open in
            if open { paletteIndex = 0 }
        }
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
        .task {
            await state.refreshMeetings()
            await state.refreshFolders()
            await state.refreshT3Projects()
        }
        .sheet(isPresented: $state.showAutoCategorizeSheet) {
            AutoCategorizeSheet {
                state.showAutoCategorizeSheet = false
            }
            .environmentObject(state)
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Let Settings or modal alerts handle their own keys.
            guard let win = NSApp.keyWindow, win.title == "Meeting Scribe" else { return event }

            if state.showCommandPalette {
                switch event.keyCode {
                case 53: // Esc
                    state.showCommandPalette = false
                    return nil
                case 125: // Down arrow
                    paletteIndex += 1
                    return nil
                case 126: // Up arrow
                    paletteIndex = max(0, paletteIndex - 1)
                    return nil
                case 36, 76: // Return / Enter
                    paletteRunNonce += 1
                    return nil
                default:
                    return event
                }
            }

            if state.showShortcutsHelp {
                if event.keyCode == 53 || event.charactersIgnoringModifiers == "?" {
                    state.showShortcutsHelp = false
                    return nil
                }
                return event
            }

            // Never intercept navigation keys while typing in any text field or editor.
            if win.firstResponder is NSText { return event }

            let mods = event.modifierFlags.intersection([.command, .option, .control])

            // ⌥← / ⌥→ switches detail tabs without breaking Option-arrow word jump inside editors.
            if mods == .option, state.detail != nil {
                switch event.keyCode {
                case 123: // Left arrow
                    state.selectAdjacentDetailTab(delta: -1)
                    return nil
                case 124: // Right arrow
                    state.selectAdjacentDetailTab(delta: 1)
                    return nil
                default:
                    break
                }
            }

            guard mods.isEmpty else { return event }

            switch event.charactersIgnoringModifiers {
            case "j":
                state.selectAdjacentMeeting(delta: 1)
                return nil
            case "k":
                state.selectAdjacentMeeting(delta: -1)
                return nil
            case "1":
                if state.detail != nil { state.activeDetailTab = .summary; return nil }
            case "2":
                if state.detail != nil { state.activeDetailTab = .transcript; return nil }
            case "3":
                if state.detail != nil { state.activeDetailTab = .notes; return nil }
            case "/":
                state.focusSearchNonce += 1
                return nil
            case "c":
                if state.activeTabCopyPayload() != nil { state.copyActiveTab(); return nil }
            case "e":
                if state.detail != nil { state.editTriggerNonce += 1; return nil }
            case "?":
                state.showShortcutsHelp.toggle()
                return nil
            default:
                break
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - Window toolbar

struct TopBar: ToolbarContent {
    @EnvironmentObject var state: AppState
    @AppStorage("liveShowNotes") private var showNotes = true
    @AppStorage("liveShowTranscript") private var showTranscript = true

    var body: some ToolbarContent {
        // Show live split toggles only while recording so reading mode stays uncluttered.
        if state.isRecording {
            ToolbarItemGroup(placement: .automatic) {
                Toggle(isOn: $showNotes) { Label("Notes", systemImage: "note.text") }
                    .labelStyle(.iconOnly)
                    .disabled(showNotes && !showTranscript)
                    .help(showNotes ? "Hide notes pane" : "Show notes pane")
                Toggle(isOn: $showTranscript) { Label("Transcript", systemImage: "text.bubble") }
                    .labelStyle(.iconOnly)
                    .disabled(showTranscript && !showNotes)
                    .help(showTranscript ? "Hide live transcript" : "Show live transcript")
            }
        }
        ToolbarItem(placement: .automatic) {
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Settings · ⌘,")
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .automatic) { recordButton }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .automatic) { recordButton }
        }
    }

    @ViewBuilder
    private var recordButton: some View {
        if state.stopping {
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Stopping…")
                }
            }
            .disabled(true)
            .help("Finalizing the audio files")
        } else if state.isRecording {
            Button {
                state.stopRecording()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill").font(.system(size: 10))
                    Text(state.elapsedString).monospacedDigit()
                }
            }
            .buttonStyle(EditorialPrimaryButtonStyle())
            .help("Stop recording and process in the background (⌘R)")
        } else {
            Button {
                state.selectedMeetingID = nil
                state.startRecording()
            } label: {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 13))
            }
            .buttonStyle(EditorialPrimaryButtonStyle())
            .accessibilityLabel("Record")
            .disabled(!state.daemonUp)
            .help(state.daemonUp ? "Start recording · ⌘R"
                                 : "Background service not running")
        }
    }
}

// MARK: - Empty state

struct EmptyMeetingState: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.elevated)
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
                Image(systemName: "waveform")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.vermilion)
            }
            Text("Ready when you are")
                .font(Theme.serifTitle(24))
                .foregroundStyle(Theme.ink)
            Text("Pick a meeting from the sidebar, or press ⌘R to capture a new call.")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            if state.daemonUp {
                Button {
                    state.selectedMeetingID = nil
                    state.startRecording()
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(.white).frame(width: 7, height: 7)
                        Text("Start Recording")
                    }
                }
                .buttonStyle(EditorialPrimaryButtonStyle())
                .padding(.top, 4)
            } else {
                Button("Start Background Service") { state.startDaemon() }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

// MARK: - Sidebar

private enum FolderSheetMode: Identifiable {
    case create(assignToMeetingID: String?)
    case edit(MeetingFolder)

    var id: String {
        switch self {
        case .create(let mid): return "create-\(mid ?? "none")"
        case .edit(let f): return "edit-\(f.id)"
        }
    }
}

struct MeetingListView: View {
    @EnvironmentObject var state: AppState
    @FocusState private var searchFocused: Bool
    @State private var folderSheet: FolderSheetMode?
    @State private var folderToDelete: MeetingFolder?
    @State private var meetingToDelete: Meeting?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                searchField
                filterBar
                folderBar
                if !state.daemonUp {
                    daemonBanner
                }
                if state.googleNeedsReconnect {
                    googleBanner
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)

            Divider().overlay(Theme.hairline)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if sections.isEmpty {
                            Text(emptyListMessage)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.inkTertiary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 36)
                        } else {
                            ForEach(sections, id: \.title) { section in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(section.title.uppercased())
                                        .font(.system(size: 10, weight: .semibold))
                                        .tracking(0.7)
                                        .foregroundStyle(Theme.inkTertiary)
                                        .padding(.horizontal, 10)
                                        .padding(.bottom, 2)
                                    ForEach(section.meetings) { m in
                                        MeetingRow(
                                            meeting: m,
                                            folderName: state.selectedFolderFilter == nil
                                                ? state.folder(for: m)?.name
                                                : nil,
                                            suggestedFolderName: state.selectedFolderFilter == nil
                                                ? state.suggestedFolder(for: m)?.name
                                                : nil,
                                            isSelected: state.selectedMeetingID == m.id
                                                || (state.isRecording && state.selectedMeetingID == nil
                                                    && m.id == state.recordingMeetingID)
                                        )
                                        .id(m.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            state.selectedMeetingID = m.id
                                        }
                                        .contextMenu {
                                            meetingContextMenu(m)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 12)
                }
                .onChange(of: state.selectedMeetingID) { _, id in
                    if let id {
                        withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo(id) }
                    }
                }
            }

            Divider().overlay(Theme.hairline)
            sidebarFooter
        }
        .background(Theme.sidebar)
        .onChange(of: state.searchQuery) {
            Task { await state.refreshMeetings() }
        }
        .onChange(of: state.focusSearchNonce) {
            if !(state.detail != nil && state.activeDetailTab == .transcript) {
                searchFocused = true
            }
        }
        .sheet(item: $folderSheet) { mode in
            switch mode {
            case .create(let assignToID):
                FolderEditorSheet(
                    heading: "New Folder",
                    confirmLabel: "Create",
                    t3Projects: state.t3Projects,
                    onCancel: { folderSheet = nil },
                    onSave: { name, project in
                        folderSheet = nil
                        state.createFolder(name: name, t3Project: project, assignToMeetingID: assignToID)
                    }
                )
            case .edit(let folder):
                FolderEditorSheet(
                    heading: "Edit Folder",
                    confirmLabel: "Save",
                    t3Projects: state.t3Projects,
                    initialName: folder.name,
                    initialProject: folder.t3Project ?? "",
                    onCancel: { folderSheet = nil },
                    onSave: { name, project in
                        folderSheet = nil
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
        .confirmationDialog(
            "Delete “\(meetingToDelete.map(rowTitle) ?? "")”?",
            isPresented: Binding(
                get: { meetingToDelete != nil },
                set: { if !$0 { meetingToDelete = nil } }
            )
        ) {
            Button("Remove from list only") {
                if let m = meetingToDelete { state.deleteMeeting(m.id, deleteFiles: false) }
                meetingToDelete = nil
            }
            Button("Delete audio & files too", role: .destructive) {
                if let m = meetingToDelete { state.deleteMeeting(m.id, deleteFiles: true) }
                meetingToDelete = nil
            }
            Button("Cancel", role: .cancel) { meetingToDelete = nil }
        } message: {
            Text("Remote pages (Notion/Google) are never touched.")
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.inkTertiary)
            TextField("Search meetings", text: $state.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink)
                .focused($searchFocused)
                .onExitCommand { searchFocused = false }
            if !state.searchQuery.isEmpty {
                Button {
                    state.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    state.showCommandPalette = true
                } label: {
                    KbdCap(text: "⌘K")
                }
                .buttonStyle(.plain)
                .help("Quick Switcher & Commands (⌘K)")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(searchFocused ? Theme.vermilion.opacity(0.45) : Theme.hairline, lineWidth: 1)
        )
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            ForEach(SidebarFilter.allCases) { item in
                let count = badgeCount(for: item)
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { state.sidebarFilter = item }
                } label: {
                    HStack(spacing: 4) {
                        Text(item.rawValue)
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(item == .failed ? Theme.amber : Theme.inkTertiary)
                        }
                    }
                    .font(.system(size: 11, weight: state.sidebarFilter == item ? .semibold : .medium))
                    .foregroundStyle(state.sidebarFilter == item ? Theme.ink : Theme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(state.sidebarFilter == item ? Theme.elevated : Color.clear)
                    )
                    .overlay(
                        Capsule().strokeBorder(state.sidebarFilter == item ? Theme.hairlineStrong : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(filterHelp(for: item))
            }
            Spacer()
        }
    }

    private func filterHelp(for item: SidebarFilter) -> String {
        switch item {
        case .all: return "Show all meetings"
        case .unsynced: return "Show meetings not synced to cloud"
        case .failed: return "Show meetings with failed processing or sync"
        }
    }

    private var folderBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if !state.folders.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { state.selectedFolderFilter = nil }
                        } label: {
                            Image(systemName: "tray.full")
                                .font(.system(size: 10.5, weight: state.selectedFolderFilter == nil ? .semibold : .medium))
                                .foregroundStyle(state.selectedFolderFilter == nil ? Theme.ink : Theme.inkSecondary)
                                .frame(width: 24, height: 22)
                                .background(Capsule().fill(state.selectedFolderFilter == nil ? Theme.elevated : Color.clear))
                                .overlay(
                                    Capsule().strokeBorder(
                                        state.selectedFolderFilter == nil ? Theme.vermilion.opacity(0.45) : Theme.hairline,
                                        lineWidth: 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("Show all folders")

                        ForEach(state.folders) { folder in
                            let selected = state.selectedFolderFilter == folder.id
                            folderChip(
                                label: folder.name,
                                count: folder.meetingCount,
                                icon: nil,
                                selected: selected
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    state.selectedFolderFilter = selected ? nil : folder.id
                                }
                            }
                            .help(folder.t3Project.map { "\(folder.name) · T3 Code: \(state.t3ProjectDisplayName(for: $0))" }
                                  ?? "\(folder.name) · uses default T3 Code project")
                            .contextMenu {
                                Button(selected ? "Show All Folders" : "Filter by \(folder.name)") {
                                    state.selectedFolderFilter = selected ? nil : folder.id
                                }
                                Button("Edit Folder…") {
                                    Task { await state.refreshT3Projects() }
                                    folderSheet = .edit(folder)
                                }
                                Divider()
                                Button("Delete Folder…", role: .destructive) { folderToDelete = folder }
                            }
                        }
                        let unfiledCount = state.meetings.filter { $0.folderId == nil }.count
                        if unfiledCount > 0 {
                            let selected = state.selectedFolderFilter == "__unfiled__"
                            folderChip(label: "Unfiled", count: unfiledCount, icon: nil, selected: selected) {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    state.selectedFolderFilter = selected ? nil : "__unfiled__"
                                }
                            }
                            .help("Show meetings not in any folder")
                        }
                    } else {
                        Button {
                            Task { await state.refreshT3Projects() }
                            folderSheet = .create(assignToMeetingID: nil)
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.inkSecondary)
                                .frame(width: 26, height: 22)
                                .background(Capsule().fill(Theme.elevatedMuted.opacity(0.75)))
                                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("New folder")
                    }
                }
            }

            if !state.folders.isEmpty {
                Button {
                    Task { await state.refreshT3Projects() }
                    folderSheet = .create(assignToMeetingID: nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.elevatedMuted, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("New folder")
            }
        }
    }

    private func folderChip(label: String, count: Int?, icon: String?, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 9.5))
                }
                Text(label)
                    .lineLimit(1)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(selected ? Theme.vermilion : Theme.inkTertiary)
                }
            }
            .font(.system(size: 11, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Theme.ink : Theme.inkSecondary)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(selected ? Theme.elevated : Color.clear))
            .overlay(
                Capsule().strokeBorder(selected ? Theme.vermilion.opacity(0.45) : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func meetingContextMenu(_ m: Meeting) -> some View {
        Button("Rename…") {
            state.startRenaming(m)
        }

        Menu("Move to Folder") {
            ForEach(state.folders) { folder in
                Button {
                    state.setMeetingFolder(m.id, folderID: folder.id)
                } label: {
                    if m.folderId == folder.id {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
            if m.folderId != nil {
                Divider()
                Button("Remove from Folder") {
                    state.setMeetingFolder(m.id, folderID: nil)
                }
            }
            Divider()
            Button("New Folder…") {
                Task { await state.refreshT3Projects() }
                folderSheet = .create(assignToMeetingID: m.id)
            }
        }

        if m.folderId == nil && !state.folders.isEmpty && !m.isProcessing {
            Button("Suggest Folder") {
                state.recommendFolderNow(m)
            }
        }

        Divider()

        if m.summaryMd != nil || m.status == "done" {
            Button("Send to T3 Code (\(state.t3ProjectLabel(for: m)))") {
                state.sendToT3Code(m)
            }
            .disabled(state.sendingToT3MeetingID != nil)
        }

        let pushTargets = (state.integrations?.outputs ?? []).filter(\.configured)
        if m.summaryMd != nil && !pushTargets.isEmpty {
            Menu("Push to") {
                ForEach(pushTargets) { integ in
                    Button(integ.label) {
                        state.push(m.id, target: integ.key)
                    }
                }
            }
        }

        Menu("Copy") {
            Button("Title") {
                state.copyText(rowTitle(m), label: "Title")
            }
            if let summary = m.summaryMd, !summary.isEmpty {
                Button("Summary") {
                    state.copyText(summary, label: "Summary")
                }
                Button("Action Items") {
                    state.copyMeetingSection(m, matching: "action item", label: "Action Items")
                }
                Button("Key Decisions") {
                    state.copyMeetingSection(m, matching: "key decision", label: "Key Decisions")
                }
            }
            if m.basePath != nil {
                Divider()
                Button("Transcript Path") {
                    state.copyTranscriptPath(m)
                }
            }
        }

        Divider()

        if !m.isProcessing {
            Button("Re-summarize") {
                state.reprocess(m.id, reuseTranscript: true)
            }
            Button("Re-transcribe & Summarize") {
                state.reprocess(m.id, reuseTranscript: false)
            }
        }

        Button("Reveal in Finder") {
            state.revealInFinder(m)
        }
        .disabled(m.basePath == nil)

        Divider()

        Button("Delete…", role: .destructive) {
            meetingToDelete = m
        }
        .disabled(m.isProcessing || m.status == "recording")
    }

    private var daemonBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.amber)
            Text("Service stopped")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
            Spacer()
            Button("Start") { state.startDaemon() }
                .buttonStyle(EditorialSecondaryButtonStyle())
        }
        .padding(9)
        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.amber.opacity(0.25), lineWidth: 1)
        )
    }

    private var googleBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.amber)
            Text("Google sign-in expired. Uploads paused.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Reconnect") { state.reconnectGoogle() }
                .buttonStyle(EditorialSecondaryButtonStyle())
        }
        .padding(9)
        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.amber.opacity(0.25), lineWidth: 1)
        )
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(state.daemonUp ? Theme.sage : Theme.amber)
                .frame(width: 6.5, height: 6.5)
            Text(state.daemonUp
                 ? "scribed v\(state.status?.daemonVersion ?? "?")"
                 : "scribed offline")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.inkTertiary)
            Spacer()
            Button {
                state.showShortcutsHelp.toggle()
            } label: {
                Image(systemName: "keyboard")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .buttonStyle(.plain)
            .help("Keyboard Shortcuts (⌘/ or ?)")

            SettingsLink {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .buttonStyle(.plain)
            .help("Open Settings (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var filteredMeetings: [Meeting] {
        state.visibleMeetings()
    }

    private func badgeCount(for item: SidebarFilter) -> Int {
        item == .all ? 0 : state.visibleMeetings(for: item).count
    }

    private var emptyListMessage: String {
        if !state.searchQuery.isEmpty { return "No matching meetings." }
        if state.selectedFolderFilter != nil { return "No meetings in this folder." }
        switch state.sidebarFilter {
        case .all: return "No meetings recorded yet."
        case .unsynced: return "Everything is synced."
        case .failed: return "No failed meetings."
        }
    }

    /// Meetings grouped by day: Today, Yesterday, This Week, then by month.
    private var sections: [(title: String, meetings: [Meeting])] {
        let cal = Calendar.current
        var out: [(title: String, meetings: [Meeting])] = []
        for m in filteredMeetings {
            var title = "Undated"
            if let d = meetingDate(m) {
                let days = cal.dateComponents([.day], from: cal.startOfDay(for: d),
                                              to: cal.startOfDay(for: .now)).day ?? 0
                title = days == 0 ? "Today" : days == 1 ? "Yesterday" : days < 7 ? "This Week"
                    : d.formatted(.dateTime.month(.wide).year())
            }
            if out.last?.title == title { out[out.count - 1].meetings.append(m) }
            else { out.append((title, [m])) }
        }
        return out
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    var folderName: String? = nil
    var suggestedFolderName: String? = nil
    let isSelected: Bool
    @State private var hovering = false

    private var syncedTargets: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for row in meeting.outputs ?? [] where row.status == "ok" && row.target != "markdown" {
            if seen.insert(row.target).inserted { out.append(row.target) }
        }
        return out
    }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isSelected ? Theme.vermilion : Color.clear)
                .frame(width: 2.5)
                .padding(.vertical, 6)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(rowTitle(meeting))
                        .lineLimit(1)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 4)
                    StatusGlyph(status: meeting.status)
                }
                HStack(spacing: 6) {
                    if let d = meetingDate(meeting) {
                        Text(d.formatted(date: .omitted, time: .shortened))
                    }
                    if let sec = meeting.durationSec {
                        Text("·")
                        Text(durationText(sec))
                    }
                    if let folderName {
                        Text("·")
                        Text(folderName)
                            .lineLimit(1)
                            .foregroundStyle(Theme.inkSecondary)
                    } else if let suggestedFolderName {
                        Text("·")
                        HStack(spacing: 2.5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8.5))
                            Text("\(suggestedFolderName)?")
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.vermilion)
                        .help("Suggested folder: \(suggestedFolderName)")
                    }
                    Spacer(minLength: 4)
                    if !syncedTargets.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(syncedTargets, id: \.self) { target in
                                SyncMicroBadge(target: target)
                            }
                        }
                    }
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Theme.activeRow
                      : hovering ? Theme.elevatedMuted.opacity(0.75) : Color.clear)
        )
        .onHover { hovering = $0 }
    }
}

/// The section header already shows the day, so drop a leading "2026-10-23 " from titles.
func rowTitle(_ m: Meeting) -> String {
    guard var t = m.title, !t.isEmpty else { return m.status == "recording" ? "Recording now" : "Untitled meeting" }
    if t.count > 11, t.prefix(10).allSatisfy({ $0.isNumber || $0 == "-" }), t.dropFirst(10).first == " " {
        t = String(t.dropFirst(11))
    }
    return t.prefix(1).uppercased() + t.dropFirst()
}

/// Only states that need attention get a glyph; finished meetings stay quiet.
struct StatusGlyph: View {
    let status: String

    var body: some View {
        switch status {
        case "recording":
            RecordingDot(size: 7.5).help("Recording")
        case "failed":
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.amber)
                .font(.system(size: 11))
                .help("Processing failed")
        case "recorded":
            Image(systemName: "circle.dashed")
                .foregroundStyle(Theme.inkTertiary)
                .font(.system(size: 11))
                .help("Not processed yet")
        case "done":
            EmptyView()
        default:
            ProgressView().controlSize(.mini).help(status.capitalized)
        }
    }
}

// MARK: - Live recording / calm notepad + floating HUD

struct LiveRecordingView: View {
    @EnvironmentObject var state: AppState
    @State private var notes: String = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var loadedFor: String?
    @AppStorage("liveShowNotes") private var showNotes = true
    @AppStorage("liveShowTranscript") private var showTranscript = true

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                liveHeaderBar
                Divider().overlay(Theme.hairline)

                HSplitView {
                    if showNotes {
                        notesCanvas
                            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if showTranscript {
                        LiveTranscriptPane()
                            .frame(minWidth: 240, idealWidth: 320, maxHeight: .infinity)
                    }
                }
            }

            floatingHUD
                .padding(.bottom, 18)
        }
        .background(Theme.canvas)
        .task(id: state.recordingMeetingID) { await loadExisting() }
    }

    private var liveHeaderBar: some View {
        HStack(spacing: 10) {
            RecordingDot(size: 8)
            Text("Live Session")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("·")
                .foregroundStyle(Theme.inkTertiary)
            Text("Notes merge into your summary when you stop")
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkSecondary)
            Spacer()
            Text(Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(Theme.inkTertiary)
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background(Theme.canvas)
    }

    private var notesCanvas: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Live Notes")
                .font(Theme.serifTitle(26))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 28)
                .padding(.top, 22)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes)
                    .font(.system(size: 14.5))
                    .lineSpacing(5)
                    .foregroundStyle(Theme.ink)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 84)
                    .onChange(of: notes) { _, newValue in
                        debounceSave(newValue)
                    }

                if notes.isEmpty {
                    Text("Jot down rough bullets, decisions, or follow-ups…")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.inkTertiary)
                        .padding(.horizontal, 29)
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }
            }
        }
        .background(Theme.canvas)
    }

    private var floatingHUD: some View {
        HStack(spacing: 12) {
            RecordingDot(size: 8)
            LiveWaveformBars()
            Text(state.elapsedString)
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(Theme.hudText)
            Text("SYS · MIC")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(Theme.hudText.opacity(0.62))

            if state.stopping {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Stopping…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.hudText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            } else {
                Button("Stop") { state.stopRecording() }
                    .buttonStyle(EditorialPrimaryButtonStyle())
                    .help("Stop recording and process (⌘R)")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(Theme.hudBg, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
    }

    private func loadExisting() async {
        guard let mid = state.recordingMeetingID, loadedFor != mid else { return }
        loadedFor = mid
        if let m = try? await state.client?.meeting(mid), let existing = m.userNotes {
            notes = existing
        } else {
            notes = ""
        }
    }

    private func debounceSave(_ text: String) {
        saveTask?.cancel()
        state.pendingSessionNotes = text
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await state.flushSessionNotes()
        }
    }
}

struct LiveTranscriptPane: View {
    @EnvironmentObject var state: AppState
    /// True while the newest line is on screen; scrolling up to read back turns it off.
    @State private var following = true

    private var live: LiveTranscript? { state.liveTranscript }
    private var lines: [LiveLine] { live?.lines ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("LIVE TRANSCRIPT")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.inkTertiary)
                Spacer()
                Text("~10s preview")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if lines.isEmpty {
                                Text(emptyText)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .padding(.top, 8)
                            }
                            ForEach(lines) { line in
                                LiveTranscriptCard(speaker: line.speaker,
                                                   text: line.text,
                                                   timestamp: line.timestamp)
                            }
                            Color.clear.frame(height: 76).id("bottom")
                                .onAppear { following = true }
                                .onDisappear { following = false }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !following {
                        Button {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Label("Latest", systemImage: "arrow.down")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .floatingGlassCapsule()
                        .padding(.bottom, 82)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: following)
                .onChange(of: lines) {
                    if following { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .background(Theme.sidebar)
    }

    private var emptyText: String {
        switch live?.state {
        case "loading": return "Loading the speech model…"
        case "running": return "Listening. Lines appear about 10 seconds after someone speaks."
        case "failed": return "Live transcript paused: \(live?.error ?? "unknown error"). Your recording is unaffected."
        case "off": return "Live transcript needs the Parakeet engine (Settings)."
        default: return "Connecting…"
        }
    }
}

// MARK: - Meeting detail with segmented tabs

struct MeetingDetailView: View {
    @EnvironmentObject var state: AppState
    @State private var notesDraft: String = ""
    @State private var notesEditing = false
    @State private var titleDraft: String = ""
    @State private var titleEditing = false
    @State private var summaryDraft: String = ""
    @State private var summaryEditing = false
    @State private var transcriptQuery: String = ""
    @FocusState private var transcriptSearchFocused: Bool
    @State private var copiedFeedback = false
    @State private var confirmDelete = false
    @State private var confirmReprocess = false
    @State private var reprocessReusesTranscript = false
    @State private var showNewFolderSheet = false

    var body: some View {
        if let m = state.detail {
            VStack(spacing: 0) {
                detailTopBar(m)
                Divider().overlay(Theme.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header(m)
                        if m.folderId == nil, let suggested = state.suggestedFolder(for: m) {
                            folderSuggestionBanner(m, suggested: suggested)
                        }
                        if m.status == "failed", let err = m.error {
                            errorBox(m, err)
                        }
                        switch state.activeDetailTab {
                        case .summary:
                            summaryTabContent(m)
                        case .notes:
                            notesTabContent(m)
                        case .transcript:
                            transcriptTabContent(m)
                        }
                    }
                    .padding(.horizontal, 34)
                    .padding(.vertical, 26)
                    .frame(maxWidth: 780, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.canvas)
            .onAppear {
                if state.pendingRenameMeetingID == m.id {
                    state.pendingRenameMeetingID = nil
                    titleDraft = m.displayTitle
                    titleEditing = true
                }
            }
            .onChange(of: m.id) {
                titleEditing = false
                summaryEditing = false
                notesEditing = false
                transcriptQuery = ""
                state.activeDetailTab = .summary
                if state.pendingRenameMeetingID == m.id {
                    state.pendingRenameMeetingID = nil
                    titleDraft = m.displayTitle
                    titleEditing = true
                }
            }
            .onChange(of: state.pendingRenameMeetingID) { _, target in
                if target == m.id {
                    state.pendingRenameMeetingID = nil
                    titleDraft = m.displayTitle
                    titleEditing = true
                }
            }
            .onChange(of: state.focusSearchNonce) {
                if state.activeDetailTab == .transcript {
                    transcriptSearchFocused = true
                }
            }
            .onChange(of: state.editTriggerNonce) {
                switch state.activeDetailTab {
                case .notes:
                    notesDraft = m.userNotes ?? ""
                    notesEditing = true
                default:
                    if let s = m.summaryMd {
                        summaryDraft = s
                        summaryEditing = true
                        state.activeDetailTab = .summary
                    }
                }
            }
            .onChange(of: state.renameTriggerNonce) {
                titleDraft = m.displayTitle
                titleEditing = true
            }
            .confirmationDialog("Delete this meeting?", isPresented: $confirmDelete) {
                Button("Remove from list only") { state.deleteMeeting(m.id, deleteFiles: false) }
                Button("Delete audio & files too", role: .destructive) {
                    state.deleteMeeting(m.id, deleteFiles: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Remote pages (Notion/Google) are never touched.")
            }
            .confirmationDialog("Replace your edited summary?", isPresented: $confirmReprocess) {
                Button("Replace Summary", role: .destructive) {
                    state.reprocess(m.id, reuseTranscript: reprocessReusesTranscript)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This writes a new summary over the one you edited.")
            }
            .sheet(isPresented: $showNewFolderSheet) {
                FolderEditorSheet(
                    heading: "New Folder",
                    confirmLabel: "Create & Move",
                    t3Projects: state.t3Projects,
                    onCancel: { showNewFolderSheet = false },
                    onSave: { name, project in
                        showNewFolderSheet = false
                        state.createFolder(name: name, t3Project: project, assignToMeetingID: m.id)
                    }
                )
            }
        }
    }

    // MARK: Detail top bar

    private func detailTopBar(_ m: Meeting) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(DetailTab.allCases) { item in
                    let hasNotes = item == .notes && !(m.userNotes ?? "").isEmpty
                    let turnCount = item == .transcript ? transcriptLines(m.transcript ?? "").count : 0
                    let selected = state.activeDetailTab == item
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { state.activeDetailTab = item }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.rawValue)
                                .lineLimit(1)
                            if hasNotes {
                                Circle().fill(Theme.vermilion).frame(width: 5, height: 5)
                            }
                            if turnCount > 0 {
                                Text("\(turnCount)")
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.inkTertiary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.ink : Theme.inkSecondary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule().fill(selected ? Theme.elevated : Color.clear)
                        )
                        .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(tabHelp(for: item, turnCount: turnCount))
                }
            }
            .padding(3)
            .background(Theme.elevatedMuted, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .fixedSize()

            Spacer(minLength: 8)

            let sendingThis = state.sendingToT3MeetingID == m.id
            let targetProjectLabel = state.t3ProjectLabel(for: m)
            Button {
                state.sendToT3Code(m)
            } label: {
                if sendingThis {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "sparkles")
                }
            }
            .buttonStyle(EditorialIconButtonStyle(size: CGSize(width: 30, height: 26), tint: Theme.vermilion))
            .fixedSize()
            .disabled(!m.canSendToT3 || state.sendingToT3MeetingID != nil)
            .accessibilityLabel("Send to T3 Code")
            .help(sendingThis ? "Starting T3 Code thread…"
                              : "Send to T3 Code (\(targetProjectLabel)) · ⌘⇧T")

            Button {
                copyActiveTab()
            } label: {
                Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(EditorialIconButtonStyle(
                size: CGSize(width: 30, height: 26),
                tint: copiedFeedback ? Theme.sage : nil
            ))
            .fixedSize()
            .disabled(state.activeTabCopyPayload() == nil)
            .accessibilityLabel("Copy")
            .help(copiedFeedback ? "Copied \(state.activeDetailTab.rawValue)"
                                 : "Copy \(state.activeDetailTab.rawValue) · ⌘⇧C")

            Menu {
                Button("Send to T3 Code (\(targetProjectLabel))") {
                    state.sendToT3Code(m)
                }
                .disabled(!m.canSendToT3 || state.sendingToT3MeetingID != nil)
                Menu("Send to T3 Code (Other Project)") {
                    let liveProjects = state.t3Projects.filter { !$0.isScratch }
                    ForEach(liveProjects) { proj in
                        Button(proj.title) {
                            state.sendToT3Code(m, projectOverride: proj.workspaceRoot)
                        }
                    }
                    if !liveProjects.isEmpty {
                        Divider()
                    }
                    Button("No project (Scratch)") {
                        state.sendToT3Code(m, projectOverride: "~/.t3/scratch")
                    }
                    Button("Choose Project Folder…") {
                        if let path = pickDirectoryPath(title: "Choose T3 Code Project Folder") {
                            state.sendToT3Code(m, projectOverride: path)
                        }
                    }
                }
                .disabled(!m.canSendToT3 || state.sendingToT3MeetingID != nil)
                Divider()
                if m.folderId == nil && !state.folders.isEmpty {
                    Button("Suggest Folder") {
                        state.recommendFolderNow(m)
                    }
                    .disabled(m.isProcessing)
                }
                Button("Rename…") {
                    titleDraft = m.displayTitle
                    titleEditing = true
                }
                Button("Edit Summary") {
                    summaryDraft = m.summaryMd ?? ""
                    summaryEditing = true
                    state.activeDetailTab = .summary
                }
                .disabled(m.summaryMd == nil)
                Divider()
                Button("Re-summarize") { reprocess(m, reuseTranscript: true) }
                    .disabled(m.isProcessing)
                Button("Re-transcribe & Summarize") { reprocess(m, reuseTranscript: false) }
                    .disabled(m.isProcessing)
                Button("Reveal in Finder") { state.revealInFinder(m) }
                Button("Copy Transcript Path") { state.copyTranscriptPath(m) }
                    .disabled(m.basePath == nil)
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 28, height: 26)
                    .background(Theme.elevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More meeting actions")
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
        .background(Theme.canvas)
    }

    private func tabHelp(for tab: DetailTab, turnCount: Int) -> String {
        switch tab {
        case .summary: return "Meeting summary · ⌘1"
        case .transcript: return turnCount > 0 ? "Full transcript (\(turnCount) turns) · ⌘2" : "Full transcript · ⌘2"
        case .notes: return "Personal meeting notes · ⌘3"
        }
    }

    // MARK: Header & inline sync strip

    @ViewBuilder
    private func header(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if titleEditing {
                HStack(spacing: 8) {
                    TextField("Meeting title", text: $titleDraft)
                        .font(Theme.serifTitle(26))
                        .foregroundStyle(Theme.ink)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .editorialCard(cornerRadius: 8)
                        .onSubmit { saveTitle(m) }
                        .onExitCommand { titleEditing = false }
                    Button("Save") { saveTitle(m) }
                        .buttonStyle(EditorialPrimaryButtonStyle())
                    Button("Cancel") { titleEditing = false }
                        .buttonStyle(EditorialSecondaryButtonStyle())
                }
            } else {
                Text(rowTitle(m))
                    .font(Theme.serifTitle(28))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .onTapGesture(count: 2) {
                        titleDraft = m.displayTitle
                        titleEditing = true
                    }
                    .help("Double-click to rename")
                    .contextMenu {
                        Button("Rename…") {
                            titleDraft = m.displayTitle
                            titleEditing = true
                        }
                        Button("Copy Title") {
                            state.copyText(rowTitle(m), label: "Title")
                        }
                        Divider()
                        Button("Reveal in Finder") { state.revealInFinder(m) }
                            .disabled(m.basePath == nil)
                        Button("Copy Transcript Path") { state.copyTranscriptPath(m) }
                            .disabled(m.basePath == nil)
                    }
            }

            HStack(spacing: 6) {
                if let d = meetingDate(m) {
                    Text(d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
                if let sec = m.durationSec {
                    Text("·").foregroundStyle(Theme.inkTertiary)
                    Text(durationText(sec))
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
                if let calTitle = m.calendar?.title, !calTitle.isEmpty {
                    Text("·").foregroundStyle(Theme.inkTertiary)
                    Text(calTitle)
                        .foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12.5))

            FlowLayout(spacing: 6, rowSpacing: 6) {
                if m.status != "done" {
                    Text(statusText(m.status))
                        .lineLimit(1)
                        .chip()
                        .fixedSize()
                }
                folderPicker(m)
                SyncInlineStrip(meeting: m)
            }
        }
        .padding(.bottom, 4)
    }

    private func folderPicker(_ m: Meeting) -> some View {
        let current = state.folder(for: m)
        return Menu {
            ForEach(state.folders) { folder in
                let suffix = folder.t3Project.map { " · \(shortProjectName($0))" } ?? ""
                Button {
                    state.setMeetingFolder(m.id, folderID: folder.id)
                } label: {
                    if current?.id == folder.id {
                        Label("\(folder.name)\(suffix)", systemImage: "checkmark")
                    } else {
                        Text("\(folder.name)\(suffix)")
                    }
                }
            }
            if current != nil {
                Divider()
                Button("Remove from Folder") {
                    state.setMeetingFolder(m.id, folderID: nil)
                }
            }
            if !state.folders.isEmpty { Divider() }
            Button("New Folder…") {
                Task { await state.refreshT3Projects() }
                showNewFolderSheet = true
            }
        } label: {
            Group {
                if let current {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.vermilion)
                        Text(current.name)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Theme.vermilionSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.vermilion.opacity(0.28), lineWidth: 1))
                } else {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(width: 26, height: 22)
                        .background(Theme.elevatedMuted, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                }
            }
            .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.map { f in
            "Folder: \(f.name) · T3 Code: \(state.t3ProjectLabel(for: m))"
        } ?? "Assign to a folder")
    }

    // MARK: Summary tab

    @ViewBuilder
    private func summaryTabContent(_ m: Meeting) -> some View {
        if summaryEditing {
            summaryEditor(m)
        } else if let summary = m.summaryMd {
            StructuredMarkdownView(
                text: summary,
                onCopiedSection: { section in state.showToast("Copied \(section)") },
                onUpdate: { updated in state.saveSummary(m.id, text: updated) },
                onEdit: {
                    summaryDraft = summary
                    summaryEditing = true
                }
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if m.isProcessing {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Processing — \(statusText(m.status))")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .editorialCard()
        } else if m.status == "recorded" {
            VStack(alignment: .leading, spacing: 10) {
                Text("Audio saved, not transcribed yet.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.inkSecondary)
                Button("Transcribe & Summarize") { state.reprocess(m.id) }
                    .buttonStyle(EditorialPrimaryButtonStyle())
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .editorialCard()
        }
    }

    // MARK: My Notes tab

    @ViewBuilder
    private func notesTabContent(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Captured Notes")
                    .font(Theme.serifHeading(16))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if notesEditing {
                    Button("Cancel") { notesEditing = false }
                        .buttonStyle(EditorialSecondaryButtonStyle())
                    Button("Save") {
                        state.saveNotes(meetingID: m.id, text: notesDraft)
                        notesEditing = false
                    }
                    .buttonStyle(EditorialPrimaryButtonStyle())
                } else {
                    if !(m.userNotes ?? "").isEmpty {
                        Button {
                            reprocess(m, reuseTranscript: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(EditorialIconButtonStyle())
                        .disabled(m.isProcessing)
                        .help("Re-summarize with notes")
                    }
                    Button {
                        notesDraft = m.userNotes ?? ""
                        notesEditing = true
                    } label: {
                        Image(systemName: (m.userNotes ?? "").isEmpty ? "plus" : "pencil")
                    }
                    .buttonStyle(EditorialIconButtonStyle())
                    .help((m.userNotes ?? "").isEmpty ? "Add notes · E" : "Edit notes · E")
                }
            }

            if notesEditing {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $notesDraft)
                        .font(.system(size: 14))
                        .lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 180)
                        .padding(14)
                        .editorialCard()
                    Text("Tip: Re-summarize after saving to fold your notes into the meeting summary.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                }
            } else if let notes = m.userNotes, !notes.isEmpty {
                StructuredMarkdownView(text: notes)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .editorialCard()
                    .contextMenu {
                        Button("Edit Notes") {
                            notesDraft = notes
                            notesEditing = true
                        }
                        Button("Copy Notes") {
                            state.copyText(notes, label: "My Notes")
                        }
                        if !m.isProcessing {
                            Divider()
                            Button("Re-summarize with Notes") {
                                reprocess(m, reuseTranscript: true)
                            }
                        }
                    }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No personal notes were captured for this meeting.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.inkSecondary)
                    Button("Add notes") {
                        notesDraft = ""
                        notesEditing = true
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .editorialCard()
            }
        }
    }

    // MARK: Transcript tab

    @ViewBuilder
    private func transcriptTabContent(_ m: Meeting) -> some View {
        if let t = m.transcript, !t.isEmpty {
            let allLines = transcriptLines(t)
            let visible = transcriptQuery.isEmpty
                ? allLines
                : allLines.filter {
                    $0.text.localizedCaseInsensitiveContains(transcriptQuery)
                        || $0.speaker.localizedCaseInsensitiveContains(transcriptQuery)
                }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.inkTertiary)
                        TextField("Filter transcript…", text: $transcriptQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .focused($transcriptSearchFocused)
                            .onExitCommand { transcriptSearchFocused = false }
                        if !transcriptQuery.isEmpty {
                            Button { transcriptQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.inkTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
                    .frame(maxWidth: 260)

                    Spacer()

                    Text("\(visible.count) turns")
                        .font(.system(size: 11.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkTertiary)
                }

                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(visible.enumerated()), id: \.offset) { i, line in
                        let newSpeaker = i == 0 || visible[i - 1].speaker != line.speaker
                        if i > 0 && newSpeaker {
                            Divider().overlay(Theme.hairline).padding(.vertical, 2)
                        }
                        TranscriptTurnRow(speaker: line.speaker,
                                          text: line.text,
                                          showsSpeaker: newSpeaker)
                            .contextMenu {
                                Button("Copy Turn") {
                                    let formatted = line.speaker.isEmpty ? line.text : "\(line.speaker): \(line.text)"
                                    state.copyText(formatted, label: "Transcript Turn")
                                }
                                Button("Copy Full Transcript") {
                                    state.copyText(t, label: "Transcript")
                                }
                                if m.basePath != nil {
                                    Divider()
                                    Button("Copy Transcript Path") {
                                        state.copyTranscriptPath(m)
                                    }
                                }
                            }
                    }
                }
            }
        } else {
            Text("No transcript available for this meeting yet.")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.inkSecondary)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .editorialCard()
        }
    }

    // MARK: Editors & errors

    @ViewBuilder
    private func summaryEditor(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Edit Summary")
                    .font(Theme.serifHeading(16))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button("Cancel") { summaryEditing = false }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                Button("Save") {
                    state.saveSummary(m.id, text: summaryDraft)
                    summaryEditing = false
                }
                .buttonStyle(EditorialPrimaryButtonStyle())
            }
            TextEditor(text: $summaryDraft)
                .font(.system(size: 13, design: .monospaced))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 380)
                .padding(14)
                .editorialCard()
            Text("Use + Push above after saving to update Notion or Google Docs with your edits.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.inkTertiary)
        }
    }

    @ViewBuilder
    private func folderSuggestionBanner(_ m: Meeting, suggested: MeetingFolder) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.vermilion)
            VStack(alignment: .leading, spacing: 2) {
                Text("Move to \(suggested.name)?")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                if let reason = m.suggestedFolderReason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button {
                state.setMeetingFolder(m.id, folderID: suggested.id)
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(EditorialPrimaryButtonStyle())
            .accessibilityLabel("Move to \(suggested.name)")
            .help("Move to \(suggested.name)")
            Button {
                state.dismissSuggestedFolder(m)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.elevatedMuted, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Dismiss suggestion")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.vermilionSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Theme.vermilion.opacity(0.25), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func errorBox(_ m: Meeting, _ err: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.amber)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Processing failed")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(err.components(separatedBy: "\n").first ?? err)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            Button("Retry") { state.reprocess(m.id, reuseTranscript: true) }
                .buttonStyle(EditorialSecondaryButtonStyle())
        }
        .padding(14)
        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.amber.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: Helpers

    private func statusText(_ status: String) -> String {
        switch status {
        case "recording": return "Recording"
        case "recorded": return "Not processed"
        case "failed": return "Failed"
        case "writing_outputs": return "Saving…"
        default: return status.capitalized + "…"
        }
    }

    private func reprocess(_ m: Meeting, reuseTranscript: Bool) {
        if m.summaryEdited == 1 {
            reprocessReusesTranscript = reuseTranscript
            confirmReprocess = true
        } else {
            state.reprocess(m.id, reuseTranscript: reuseTranscript)
        }
    }

    private func saveTitle(_ m: Meeting) {
        state.renameMeeting(m.id, title: titleDraft)
        titleEditing = false
    }

    private func copyActiveTab() {
        state.copyActiveTab()
        copiedFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            copiedFeedback = false
        }
    }
}

// MARK: - Inline sync chips + single "+ Push" popover menu

struct SyncInlineStrip: View {
    @EnvironmentObject var state: AppState
    let meeting: Meeting

    private var allIntegrations: [IntegrationInfo] {
        state.integrations?.outputs ?? []
    }

    private func latestRow(for key: String) -> OutputRow? {
        (meeting.outputs ?? []).first { $0.target == key }
    }

    var body: some View {
        Group {
            if let t3Row = latestRow(for: "t3code"), t3Row.status == "ok" {
                t3CodeBadge(row: t3Row)
            }
            ForEach(allIntegrations) { integ in
                if let latest = latestRow(for: integ.key) {
                    syncedBadge(integ: integ, row: latest)
                }
            }

            if !allIntegrations.isEmpty && meeting.summaryMd != nil {
                Menu {
                    ForEach(allIntegrations) { integ in
                        let pushed = latestRow(for: integ.key) != nil
                        Button {
                            state.push(meeting.id, target: integ.key)
                        } label: {
                            Label(
                                integ.configured
                                    ? (pushed ? "Re-push to \(shortName(integ))" : "Push to \(shortName(integ))")
                                    : "\(shortName(integ)) (not set up)",
                                systemImage: iconName(for: integ.key)
                            )
                        }
                        .disabled(!integ.configured)
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(width: 26, height: 22)
                        .background(Theme.elevatedMuted, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                        .fixedSize()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Push to Notion, Google Drive, or Markdown")
            }
        }
    }

    @ViewBuilder
    private func t3CodeBadge(row: OutputRow) -> some View {
        if let urlStr = row.url, !urlStr.isEmpty {
            Button {
                state.openT3CodeURL(urlStr)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(Theme.sage)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Theme.sageSoft, in: Capsule())
                .fixedSize()
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Open thread in T3 Code")
            .help("Open thread in T3 Code")
            .contextMenu {
                Button("Open in T3 Code") { state.openT3CodeURL(urlStr) }
                Button("Copy Thread Link") { state.copyText(urlStr, label: "T3 Code Link") }
            }
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.sage)
                .frame(width: 24, height: 22)
                .background(Theme.sageSoft, in: Capsule())
                .fixedSize()
                .help("Sent to T3 Code")
        }
    }

    @ViewBuilder
    private func syncedBadge(integ: IntegrationInfo, row: OutputRow) -> some View {
        let isOK = row.status == "ok"
        if isOK, let urlStr = row.url, urlStr.hasPrefix("http"), let url = URL(string: urlStr) {
            Link(destination: url) {
                HStack(spacing: 3) {
                    Image(systemName: iconName(for: integ.key)).font(.system(size: 10, weight: .medium))
                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(Theme.sage)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Theme.sageSoft, in: Capsule())
                .fixedSize()
            }
            .fixedSize()
            .accessibilityLabel("Open in \(integ.label)")
            .help("Open in \(integ.label)")
            .contextMenu {
                Button("Open in \(integ.label)") { NSWorkspace.shared.open(url) }
                Button("Copy Link") { state.copyText(urlStr, label: "\(shortName(integ)) Link") }
                if integ.configured {
                    Divider()
                    Button("Re-push to \(shortName(integ))") { state.push(meeting.id, target: integ.key) }
                }
            }
        } else if isOK {
            Image(systemName: iconName(for: integ.key))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.sage)
                .frame(width: 24, height: 22)
                .background(Theme.sageSoft, in: Capsule())
                .fixedSize()
                .accessibilityLabel("Saved to \(integ.label)")
                .help("Saved to \(integ.label)")
                .contextMenu {
                    if let path = row.url, !path.isEmpty {
                        Button("Copy Path") { state.copyText(path, label: "\(shortName(integ)) Path") }
                    }
                    if integ.configured {
                        Button("Re-save to \(shortName(integ))") { state.push(meeting.id, target: integ.key) }
                    }
                }
        } else {
            Button {
                state.push(meeting.id, target: integ.key)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5))
                    Image(systemName: iconName(for: integ.key)).font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(Theme.amber)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Theme.amberSoft, in: Capsule())
                .fixedSize()
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Retry \(integ.label)")
            .help("Retry \(shortName(integ)) — \(row.detail ?? "push failed")")
            .contextMenu {
                Button("Retry \(shortName(integ))") { state.push(meeting.id, target: integ.key) }
            }
        }
    }

    private func shortName(_ integ: IntegrationInfo) -> String {
        switch integ.key {
        case "markdown": return "Markdown"
        case "notion": return "Notion"
        case "gdocs": return "Google Doc"
        case "gdrive": return "Drive"
        default: return integ.label
        }
    }

    private func iconName(for key: String) -> String {
        switch key {
        case "markdown": return "doc.text"
        case "notion": return "book.pages"
        case "gdocs": return "doc.richtext"
        case "gdrive": return "externaldrive.badge.icloud"
        default: return "square.and.arrow.up"
        }
    }
}

// MARK: - Structured block markdown renderer

private enum MDBlock: Identifiable {
    case heading(id: Int, level: Int, text: String, sectionBody: String?)
    case callout(id: Int, text: String)
    case bullet(id: Int, text: String)
    case numbered(id: Int, marker: String, text: String)
    case checkbox(id: Int, lineIndex: Int, checked: Bool, text: String)
    case divider(id: Int)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _, _), .callout(let id, _), .bullet(let id, _),
             .numbered(let id, _, _), .checkbox(let id, _, _, _),
             .divider(let id), .paragraph(let id, _):
            return id
        }
    }
}

/// Renders markdown into structured blocks with Bear-style callouts, inline section copy, and interactive checkboxes.
struct StructuredMarkdownView: View {
    let text: String
    var onCopiedSection: ((String) -> Void)? = nil
    var onUpdate: ((String) -> Void)? = nil
    var onEdit: (() -> Void)? = nil

    private var blocks: [MDBlock] {
        let lines = text.components(separatedBy: "\n")
        var result: [MDBlock] = []
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            if trimmed == "---" || trimmed == "***" {
                result.append(.divider(id: i))
                i += 1
            } else if let heading = parseMarkdownHeading(trimmed) {
                let body = extractSectionBody(lines: lines, headingIndex: i, level: heading.level)
                result.append(.heading(id: i, level: heading.level, text: heading.title, sectionBody: body))
                i += 1
            } else if trimmed.hasPrefix("> ") {
                var quoteLines: [String] = []
                let start = i
                while i < lines.count {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    if q.hasPrefix("> ") { quoteLines.append(String(q.dropFirst(2))); i += 1 }
                    else if q == ">" { quoteLines.append(""); i += 1 }
                    else { break }
                }
                result.append(.callout(id: start, text: quoteLines.joined(separator: "\n")))
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                result.append(.checkbox(id: i, lineIndex: i, checked: false, text: String(trimmed.dropFirst(6))))
                i += 1
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                        || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                result.append(.checkbox(id: i, lineIndex: i, checked: true, text: String(trimmed.dropFirst(6))))
                i += 1
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                result.append(.bullet(id: i, text: String(trimmed.dropFirst(2))))
                i += 1
            } else if let dot = numberedPrefix(trimmed) {
                result.append(.numbered(id: i, marker: dot.marker, text: dot.body))
                i += 1
            } else {
                var para: [String] = []
                let start = i
                while i < lines.count {
                    let cur = lines[i].trimmingCharacters(in: .whitespaces)
                    if cur.isEmpty || cur == "---" || cur == "***" || cur.hasPrefix("#")
                        || cur.hasPrefix("> ") || cur.hasPrefix("- ") || cur.hasPrefix("* ")
                        || numberedPrefix(cur) != nil {
                        break
                    }
                    para.append(cur)
                    i += 1
                }
                result.append(.paragraph(id: start, text: para.joined(separator: " ")))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let content, let sectionBody):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(inline(content))
                            .font(headingFont(level))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        if let sectionBody, !sectionBody.isEmpty {
                            SectionCopyButton(text: sectionBody, sectionTitle: content, onCopied: onCopiedSection)
                        }
                    }
                    .padding(.top, level == 1 ? 10 : 8)
                    .padding(.bottom, 1)
                    .contextMenu {
                        if let sectionBody, !sectionBody.isEmpty {
                            Button("Copy \(content)") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(sectionBody, forType: .string)
                                onCopiedSection?(content)
                            }
                        }
                        if let onEdit {
                            Button("Edit Summary") { onEdit() }
                        }
                    }

                case .callout(_, let content):
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(Theme.calloutAccent)
                            .frame(width: 3)
                        Text(inline(content))
                            .font(.system(size: 13.5))
                            .lineSpacing(4.5)
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .background(Theme.calloutBg)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .padding(.vertical, 2)

                case .bullet(_, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(Theme.inkTertiary)
                            .frame(width: 4.5, height: 4.5)
                            .offset(y: -2)
                        Text(inline(content))
                            .font(.system(size: 14))
                            .lineSpacing(4.5)
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                    }
                    .padding(.leading, 4)

                case .numbered(_, let marker, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Theme.inkTertiary)
                            .frame(minWidth: 20, alignment: .trailing)
                        Text(inline(content))
                            .font(.system(size: 14))
                            .lineSpacing(4.5)
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                    }

                case .checkbox(_, let lineIndex, let checked, let content):
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            toggleCheckbox(at: lineIndex, currentlyChecked: checked)
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(checked ? Theme.vermilion : Theme.elevated)
                                    .frame(width: 16, height: 16)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                            .strokeBorder(checked ? Theme.vermilion : Theme.hairlineStrong, lineWidth: 1.25)
                                    )
                                if checked {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.top, 2)
                        }
                        .buttonStyle(.plain)
                        .disabled(onUpdate == nil)

                        Text(inline(content))
                            .font(.system(size: 14))
                            .lineSpacing(4)
                            .foregroundStyle(checked ? Theme.inkTertiary : Theme.ink)
                            .strikethrough(checked, color: Theme.inkTertiary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 1)
                    .contextMenu {
                        if onUpdate != nil {
                            Button(checked ? "Mark Incomplete" : "Mark Complete") {
                                toggleCheckbox(at: lineIndex, currentlyChecked: checked)
                            }
                        }
                        Button("Copy Action Item") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(content, forType: .string)
                            onCopiedSection?("Action Item")
                        }
                        if let onEdit {
                            Divider()
                            Button("Edit Summary") { onEdit() }
                        }
                    }

                case .divider:
                    Divider()
                        .overlay(Theme.hairline)
                        .padding(.vertical, 6)

                case .paragraph(_, let content):
                    Text(inline(content))
                        .font(.system(size: 14.5))
                        .lineSpacing(5)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return Theme.serifTitle(21)
        case 2: return Theme.serifHeading(17)
        default: return .system(size: 14.5, weight: .semibold)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    private func numberedPrefix(_ s: String) -> (marker: String, body: String)? {
        guard let dot = s.firstIndex(of: "."), dot != s.startIndex else { return nil }
        let digits = s[..<dot]
        guard digits.count <= 3, digits.allSatisfy(\.isNumber) else { return nil }
        let after = s.index(after: dot)
        guard after < s.endIndex, s[after] == " " else { return nil }
        return ("\(digits).", String(s[s.index(after: after)...]))
    }

    private func toggleCheckbox(at lineIndex: Int, currentlyChecked: Bool) {
        guard let onUpdate else { return }
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex) else { return }
        let old = lines[lineIndex]
        if currentlyChecked {
            lines[lineIndex] = old
                .replacingOccurrences(of: "- [x] ", with: "- [ ] ")
                .replacingOccurrences(of: "- [X] ", with: "- [ ] ")
                .replacingOccurrences(of: "* [x] ", with: "* [ ] ")
                .replacingOccurrences(of: "* [X] ", with: "* [ ] ")
        } else {
            lines[lineIndex] = old
                .replacingOccurrences(of: "- [ ] ", with: "- [x] ")
                .replacingOccurrences(of: "* [ ] ", with: "* [x] ")
        }
        onUpdate(lines.joined(separator: "\n"))
    }
}


// MARK: - Command Palette (⌘K)

private struct PaletteEntry: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let icon: String
    let shortcut: String?
    let category: String
    let action: () -> Void
}

struct CommandPaletteOverlay: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openSettings) private var openSettings
    @Binding var selectedIndex: Int
    @Binding var runNonce: Int
    @State private var query = ""
    @FocusState private var queryFocused: Bool

    private var entries: [PaletteEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = commandEntries + meetingEntries
        guard !q.isEmpty else { return Array(all.prefix(14)) }
        let words = q.split(separator: " ")
        return all.filter { entry in
            let haystack = "\(entry.title) \(entry.subtitle ?? "") \(entry.category)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    private var commandEntries: [PaletteEntry] {
        var list: [PaletteEntry] = []

        if state.isRecording {
            list.append(PaletteEntry(
                id: "cmd-stop", title: "Stop Recording", subtitle: "Finish and process in background",
                icon: "stop.circle.fill", shortcut: "⌘R", category: "Recording",
                action: { state.stopRecording() }
            ))
        } else if state.daemonUp {
            list.append(PaletteEntry(
                id: "cmd-rec", title: "Start Recording", subtitle: "Capture system audio + microphone",
                icon: "record.circle", shortcut: "⌘R", category: "Recording",
                action: { state.selectedMeetingID = nil; state.startRecording() }
            ))
        }

        if let m = state.detail {
            if m.canSendToT3 {
                list.append(PaletteEntry(
                    id: "cmd-send-t3",
                    title: "Send to T3 Code",
                    subtitle: "\(rowTitle(m)) → \(state.t3ProjectLabel(for: m))",
                    icon: "sparkles", shortcut: "⌘⇧T", category: "T3 Code",
                    action: { state.sendToT3Code(m) }
                ))
            }
            for folder in state.folders where folder.id != m.folderId {
                list.append(PaletteEntry(
                    id: "cmd-move-\(folder.id)",
                    title: "Move to Folder: \(folder.name)",
                    subtitle: folder.t3Project.map { "T3 project: \(shortProjectName($0))" },
                    icon: "folder", shortcut: nil, category: "Folder",
                    action: { state.setMeetingFolder(m.id, folderID: folder.id) }
                ))
            }
            if m.folderId != nil {
                list.append(PaletteEntry(
                    id: "cmd-move-none",
                    title: "Remove from Folder",
                    subtitle: rowTitle(m),
                    icon: "folder.badge.minus", shortcut: nil, category: "Folder",
                    action: { state.setMeetingFolder(m.id, folderID: nil) }
                ))
            }
            if m.summaryMd != nil {
                list.append(PaletteEntry(
                    id: "cmd-copy-actions", title: "Copy Action Items", subtitle: rowTitle(m),
                    icon: "checklist", shortcut: "⌘⇧A", category: "Copy",
                    action: { state.copySection(matching: "action item", label: "Action Items") }
                ))
                list.append(PaletteEntry(
                    id: "cmd-copy-decisions", title: "Copy Key Decisions", subtitle: rowTitle(m),
                    icon: "sparkles", shortcut: "⌘⇧D", category: "Copy",
                    action: { state.copySection(matching: "key decision", label: "Key Decisions") }
                ))
            }
            if state.activeTabCopyPayload() != nil {
                list.append(PaletteEntry(
                    id: "cmd-copy-active", title: "Copy \(state.activeDetailTab.rawValue)", subtitle: rowTitle(m),
                    icon: "doc.on.doc", shortcut: "⌘⇧C", category: "Copy",
                    action: { state.copyActiveTab() }
                ))
            }
            list.append(PaletteEntry(
                id: "cmd-tab-sum", title: "Switch to Summary", subtitle: nil,
                icon: "doc.text", shortcut: "⌘1", category: "Navigate",
                action: { state.activeDetailTab = .summary }
            ))
            list.append(PaletteEntry(
                id: "cmd-tab-tx", title: "Switch to Transcript", subtitle: nil,
                icon: "text.bubble", shortcut: "⌘2", category: "Navigate",
                action: { state.activeDetailTab = .transcript }
            ))
            list.append(PaletteEntry(
                id: "cmd-tab-notes", title: "Switch to My Notes", subtitle: nil,
                icon: "note.text", shortcut: "⌘3", category: "Navigate",
                action: { state.activeDetailTab = .notes }
            ))
            list.append(PaletteEntry(
                id: "cmd-edit", title: "Edit \(state.activeDetailTab == .notes ? "My Notes" : "Summary")",
                subtitle: rowTitle(m), icon: "pencil", shortcut: "⌘E", category: "Meeting",
                action: { state.editTriggerNonce += 1 }
            ))
            list.append(PaletteEntry(
                id: "cmd-rename", title: "Rename Meeting", subtitle: rowTitle(m),
                icon: "character.cursor.ibeam", shortcut: "⌘⇧R", category: "Meeting",
                action: { state.renameTriggerNonce += 1 }
            ))
            if !m.isProcessing {
                list.append(PaletteEntry(
                    id: "cmd-resum", title: "Re-summarize Meeting", subtitle: "Reuse existing transcript",
                    icon: "arrow.clockwise", shortcut: nil, category: "Meeting",
                    action: { state.reprocess(m.id, reuseTranscript: true) }
                ))
            }
            if m.summaryMd != nil {
                for integ in (state.integrations?.outputs ?? []) where integ.configured {
                    list.append(PaletteEntry(
                        id: "cmd-push-\(integ.key)", title: "Push to \(integ.label)", subtitle: rowTitle(m),
                        icon: "arrow.up.forward.square", shortcut: nil, category: "Sync",
                        action: { state.push(m.id, target: integ.key) }
                    ))
                }
            }
            list.append(PaletteEntry(
                id: "cmd-finder", title: "Reveal Meeting in Finder", subtitle: rowTitle(m),
                icon: "folder", shortcut: nil, category: "Meeting",
                action: { state.revealInFinder(m) }
            ))
        }

        if state.unfiledDoneCount > 0 {
            list.append(PaletteEntry(
                id: "cmd-auto-categorize",
                title: "Auto-Categorize Unfiled Meetings…",
                subtitle: "Group \(state.unfiledDoneCount) unfiled transcripts into recommended folders",
                icon: "sparkles", shortcut: nil, category: "Folder",
                action: { state.showAutoCategorizeSheet = true }
            ))
        }

        for f in SidebarFilter.allCases {
            list.append(PaletteEntry(
                id: "cmd-filter-\(f.rawValue)", title: "Filter Sidebar: \(f.rawValue)", subtitle: nil,
                icon: "line.3.horizontal.decrease.circle", shortcut: nil, category: "Navigate",
                action: { state.sidebarFilter = f }
            ))
        }

        list.append(PaletteEntry(
            id: "cmd-settings", title: "Open Settings", subtitle: "Destinations & System Health",
            icon: "gearshape", shortcut: "⌘,", category: "Navigate",
            action: { openSettings() }
        ))

        list.append(PaletteEntry(
            id: "cmd-shortcuts", title: "Keyboard Shortcuts", subtitle: "View all keybindings",
            icon: "keyboard", shortcut: "⌘/", category: "Help",
            action: { state.showShortcutsHelp = true }
        ))

        return list
    }

    private var meetingEntries: [PaletteEntry] {
        state.meetings.map { m in
            var parts: [String] = []
            if let d = meetingDate(m) {
                parts.append(d.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
            }
            if let sec = m.durationSec { parts.append(durationText(sec)) }
            return PaletteEntry(
                id: "mtg-\(m.id)",
                title: rowTitle(m),
                subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
                icon: m.status == "recording" ? "record.circle.fill" : "doc.plaintext",
                shortcut: nil,
                category: "Meetings",
                action: { state.selectedMeetingID = m.id }
            )
        }
    }

    var body: some View {
        let items = entries
        let clampedIndex = items.isEmpty ? 0 : min(max(selectedIndex, 0), items.count - 1)

        ZStack(alignment: .top) {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { state.showCommandPalette = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.inkTertiary)
                    TextField("Jump to a meeting or run a command…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                        .focused($queryFocused)
                    KbdCap(text: "ESC")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider().overlay(Theme.hairline)

                if items.isEmpty {
                    Text("No matching meetings or commands.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.inkTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    let isActive = idx == clampedIndex
                                    Button {
                                        execute(item)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: item.icon)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(isActive ? Theme.vermilion : Theme.inkSecondary)
                                                .frame(width: 18)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                if let sub = item.subtitle {
                                                    Text(sub)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(Theme.inkTertiary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 8)
                                            Text(item.category)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Theme.inkTertiary)
                                            if let key = item.shortcut {
                                                KbdCap(text: key)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(isActive ? Theme.activeRow : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                    .onHover { over in
                                        if over { selectedIndex = idx }
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 340)
                        .onChange(of: clampedIndex) { _, idx in
                            if items.indices.contains(idx) {
                                proxy.scrollTo(items[idx].id)
                            }
                        }
                    }
                }

                Divider().overlay(Theme.hairline)

                HStack(spacing: 14) {
                    HStack(spacing: 4) { KbdCap(text: "↑"); KbdCap(text: "↓"); Text("Navigate") }
                    HStack(spacing: 4) { KbdCap(text: "↵"); Text("Run") }
                    Spacer()
                    Text("\(items.count) results").monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.inkTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.sidebar.opacity(0.6))
            }
            .frame(width: 520)
            .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.32), radius: 28, y: 12)
            .padding(.top, 64)
        }
        .onAppear {
            query = ""
            selectedIndex = 0
            queryFocused = true
        }
        .onChange(of: query) {
            selectedIndex = 0
        }
        .onChange(of: selectedIndex) { _, newVal in
            if !items.isEmpty && newVal >= items.count {
                selectedIndex = items.count - 1
            }
        }
        .onChange(of: runNonce) {
            if items.indices.contains(clampedIndex) {
                execute(items[clampedIndex])
            }
        }
    }

    private func execute(_ item: PaletteEntry) {
        state.showCommandPalette = false
        item.action()
    }
}

// MARK: - Keyboard Shortcuts Cheatsheet (⌘/ or ?)

struct ShortcutsHelpOverlay: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { state.showShortcutsHelp = false }

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Keyboard Shortcuts")
                        .font(Theme.serifTitle(20))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button {
                        state.showShortcutsHelp = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(width: 24, height: 24)
                            .background(Theme.elevatedMuted, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 14) {
                        shortcutGroup("Navigation", rows: [
                            ("Quick Switcher & Commands", ["⌘K"]),
                            ("Next / Previous Meeting", ["⌥↓", "⌥↑"]),
                            ("Next / Previous Tab", ["⌥←", "⌥→"]),
                            ("Next / Previous (Linear)", ["J", "K"]),
                            ("Summary / Transcript / Notes", ["⌘1", "⌘2", "⌘3"]),
                            ("Search Meetings or Transcript", ["⌘F", "/"]),
                            ("Open Settings", ["⌘,"]),
                            ("Show Shortcuts", ["⌘/", "?"])
                        ])
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 14) {
                        shortcutGroup("Meeting & Copy", rows: [
                            ("Send to T3 Code", ["⌘⇧T"]),
                            ("Copy Active View", ["⌘⇧C", "C"]),
                            ("Copy Action Items", ["⌘⇧A"]),
                            ("Copy Key Decisions", ["⌘⇧D"]),
                            ("Edit Summary or Notes", ["⌘E", "E"]),
                            ("Rename Meeting", ["⌘⇧R"]),
                            ("Start / Stop Recording", ["⌘R"])
                        ])

                        shortcutGroup("Settings Window", rows: [
                            ("Move Focus", ["Tab", "↑↓"]),
                            ("Toggle / Activate", ["Space", "⏎"]),
                            ("Switch Pane", ["⌥←", "⌥→"])
                        ])
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Text("Single-key shortcuts (J, K, 1–3, C, E, /, ?) automatically pause while you type in any text field.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(22)
            .frame(width: 580)
            .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.32), radius: 28, y: 12)
        }
    }

    private func shortcutGroup(_ title: String, rows: [(String, [String])]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Theme.inkTertiary)
            VStack(spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        Text(row.0)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 8)
                        HStack(spacing: 4) {
                            ForEach(row.1, id: \.self) { cap in
                                KbdCap(text: cap)
                            }
                        }
                    }
                }
            }
        }
    }
}
