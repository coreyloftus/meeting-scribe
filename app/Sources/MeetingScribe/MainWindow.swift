// Main window: Warm Editorial sidebar, tabbed detail canvas, and calm live recording view.
import AppKit
import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var state: AppState

    var body: some View {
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
        .task { await state.refreshMeetings() }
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
                    .disabled(showNotes && !showTranscript)
                    .help(showNotes ? "Hide notes pane" : "Show notes pane")
                Toggle(isOn: $showTranscript) { Label("Transcript", systemImage: "text.bubble") }
                    .disabled(showTranscript && !showNotes)
                    .help(showTranscript ? "Hide live transcript" : "Show live transcript")
            }
        }
        ToolbarItem(placement: .automatic) {
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Settings (⌘,)")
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
                HStack(spacing: 5) {
                    Circle().fill(.white).frame(width: 7, height: 7)
                    Text("Record")
                }
            }
            .buttonStyle(EditorialPrimaryButtonStyle())
            .accessibilityLabel("Record")
            .disabled(!state.daemonUp)
            .help(state.daemonUp ? "Start recording system audio + mic (⌘R)"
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

enum SidebarFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unsynced = "Unsynced"
    case failed = "Failed"
    var id: String { rawValue }
}

struct MeetingListView: View {
    @EnvironmentObject var state: AppState
    @State private var filter: SidebarFilter = .all

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                searchField
                filterBar
                if !state.daemonUp {
                    daemonBanner
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)

            Divider().overlay(Theme.hairline)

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
                                        isSelected: state.selectedMeetingID == m.id
                                            || (state.isRecording && state.selectedMeetingID == nil
                                                && m.id == state.recordingMeetingID)
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        state.selectedMeetingID = m.id
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }

            Divider().overlay(Theme.hairline)
            sidebarFooter
        }
        .background(Theme.sidebar)
        .onChange(of: state.searchQuery) {
            Task { await state.refreshMeetings() }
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
            if !state.searchQuery.isEmpty {
                Button {
                    state.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            ForEach(SidebarFilter.allCases) { item in
                let count = badgeCount(for: item)
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { filter = item }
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
                    .font(.system(size: 11, weight: filter == item ? .semibold : .medium))
                    .foregroundStyle(filter == item ? Theme.ink : Theme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(filter == item ? Theme.elevated : Color.clear)
                    )
                    .overlay(
                        Capsule().strokeBorder(filter == item ? Theme.hairlineStrong : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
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

    private var sidebarFooter: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(state.daemonUp ? Theme.sage : Theme.amber)
                .frame(width: 6.5, height: 6.5)
            Text(state.daemonUp
                 ? "scribed v\(state.status?.daemonVersion ?? "?")"
                 : "scribed offline")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.inkTertiary)
            Spacer()
            SettingsLink {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .buttonStyle(.plain)
            .help("Open Settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var filteredMeetings: [Meeting] {
        switch filter {
        case .all:
            return state.meetings
        case .unsynced:
            return state.meetings.filter { m in
                let cloud = (m.outputs ?? []).filter { $0.status == "ok" && $0.target != "markdown" }
                return m.status == "done" && cloud.isEmpty
            }
        case .failed:
            return state.meetings.filter { m in
                m.status == "failed" || (m.outputs ?? []).contains { $0.status == "failed" }
            }
        }
    }

    private func badgeCount(for item: SidebarFilter) -> Int {
        switch item {
        case .all: return 0
        case .unsynced:
            return state.meetings.filter { m in
                let cloud = (m.outputs ?? []).filter { $0.status == "ok" && $0.target != "markdown" }
                return m.status == "done" && cloud.isEmpty
            }.count
        case .failed:
            return state.meetings.filter { m in
                m.status == "failed" || (m.outputs ?? []).contains { $0.status == "failed" }
            }.count
        }
    }

    private var emptyListMessage: String {
        if !state.searchQuery.isEmpty { return "No matching meetings." }
        switch filter {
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

enum DetailTab: String, CaseIterable, Identifiable {
    case summary = "Summary"
    case notes = "My Notes"
    case transcript = "Transcript"
    var id: String { rawValue }
}

struct MeetingDetailView: View {
    @EnvironmentObject var state: AppState
    @State private var tab: DetailTab = .summary
    @State private var notesDraft: String = ""
    @State private var notesEditing = false
    @State private var titleDraft: String = ""
    @State private var titleEditing = false
    @State private var summaryDraft: String = ""
    @State private var summaryEditing = false
    @State private var transcriptQuery: String = ""
    @State private var copiedFeedback = false
    @State private var confirmDelete = false
    @State private var confirmReprocess = false
    @State private var reprocessReusesTranscript = false

    var body: some View {
        if let m = state.detail {
            VStack(spacing: 0) {
                detailTopBar(m)
                Divider().overlay(Theme.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header(m)
                        if m.status == "failed", let err = m.error {
                            errorBox(m, err)
                        }
                        switch tab {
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
            .onChange(of: m.id) {
                titleEditing = false
                summaryEditing = false
                notesEditing = false
                transcriptQuery = ""
                tab = .summary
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
        }
    }

    // MARK: Detail top bar

    private func detailTopBar(_ m: Meeting) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(DetailTab.allCases) { item in
                    let hasNotes = item == .notes && !(m.userNotes ?? "").isEmpty
                    let turnCount = item == .transcript ? transcriptLines(m.transcript ?? "").count : 0
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { tab = item }
                    } label: {
                        HStack(spacing: 5) {
                            Text(item.rawValue)
                            if hasNotes {
                                Circle().fill(Theme.vermilion).frame(width: 5, height: 5)
                            }
                            if turnCount > 0 {
                                Text("\(turnCount)")
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.inkTertiary)
                            }
                        }
                        .font(.system(size: 12, weight: tab == item ? .semibold : .medium))
                        .foregroundStyle(tab == item ? Theme.ink : Theme.inkSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(tab == item ? Theme.elevated : Color.clear)
                        )
                        .shadow(color: tab == item ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Theme.elevatedMuted, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))

            Spacer()

            Button {
                copyActiveTab(m)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                    Text(copiedFeedback ? "Copied" : "Copy")
                }
            }
            .buttonStyle(EditorialSecondaryButtonStyle())
            .disabled(copyableText(m) == nil)

            Menu {
                Button("Rename…") {
                    titleDraft = m.displayTitle
                    titleEditing = true
                }
                Button("Edit Summary") {
                    summaryDraft = m.summaryMd ?? ""
                    summaryEditing = true
                    tab = .summary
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
        }
        .padding(.horizontal, 24)
        .frame(height: 48)
        .background(Theme.canvas)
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
            }

            HStack(spacing: 8) {
                if let d = meetingDate(m) {
                    Text(d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                        .foregroundStyle(Theme.inkSecondary)
                }
                if let sec = m.durationSec {
                    Text("·").foregroundStyle(Theme.inkTertiary)
                    Text(durationText(sec))
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary)
                }
                if m.status != "done" {
                    Text(statusText(m.status)).chip()
                }
                SyncInlineStrip(meeting: m)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12.5))
        }
        .padding(.bottom, 4)
    }

    // MARK: Summary tab

    @ViewBuilder
    private func summaryTabContent(_ m: Meeting) -> some View {
        if summaryEditing {
            summaryEditor(m)
        } else if let summary = m.summaryMd {
            StructuredMarkdownView(text: summary) { updated in
                state.saveSummary(m.id, text: updated)
            }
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
                        Button("Re-summarize with notes") { reprocess(m, reuseTranscript: true) }
                            .buttonStyle(EditorialSecondaryButtonStyle())
                            .disabled(m.isProcessing)
                    }
                    Button((m.userNotes ?? "").isEmpty ? "Add notes" : "Edit") {
                        notesDraft = m.userNotes ?? ""
                        notesEditing = true
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle())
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
                    Text("Tip: Click Re-summarize after saving to fold your notes into the meeting summary.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                }
            } else if let notes = m.userNotes, !notes.isEmpty {
                StructuredMarkdownView(text: notes)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .editorialCard()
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

    private func copyableText(_ m: Meeting) -> String? {
        switch tab {
        case .summary: return m.summaryMd
        case .notes: return (m.userNotes ?? "").isEmpty ? nil : m.userNotes
        case .transcript: return (m.transcript ?? "").isEmpty ? nil : m.transcript
        }
    }

    private func copyActiveTab(_ m: Meeting) {
        guard let text = copyableText(m) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
        HStack(spacing: 6) {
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
                    HStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                        Text("Push")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Theme.elevatedMuted, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Send this meeting to another destination")
            }
        }
    }

    @ViewBuilder
    private func syncedBadge(integ: IntegrationInfo, row: OutputRow) -> some View {
        let isOK = row.status == "ok"
        if isOK, let urlStr = row.url, urlStr.hasPrefix("http"), let url = URL(string: urlStr) {
            Link(destination: url) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                    Text(shortName(integ))
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.sage)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Theme.sageSoft, in: Capsule())
            }
            .help("Open in \(integ.label)")
        } else if isOK {
            HStack(spacing: 4) {
                Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                Text(shortName(integ))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.sage)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Theme.sageSoft, in: Capsule())
            .help("Saved to \(integ.label)")
        } else {
            Button {
                state.push(meeting.id, target: integ.key)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10))
                    Text("Retry \(shortName(integ))")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.amber)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Theme.amberSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(row.detail ?? "Push failed — click to retry")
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
    case heading(id: Int, level: Int, text: String)
    case callout(id: Int, text: String)
    case bullet(id: Int, text: String)
    case numbered(id: Int, marker: String, text: String)
    case checkbox(id: Int, lineIndex: Int, checked: Bool, text: String)
    case divider(id: Int)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _), .callout(let id, _), .bullet(let id, _),
             .numbered(let id, _, _), .checkbox(let id, _, _, _),
             .divider(let id), .paragraph(let id, _):
            return id
        }
    }
}

/// Renders markdown into structured blocks with Bear-style callouts and interactive checkboxes.
struct StructuredMarkdownView: View {
    let text: String
    var onUpdate: ((String) -> Void)? = nil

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
            } else if trimmed.hasPrefix("### ") {
                result.append(.heading(id: i, level: 3, text: String(trimmed.dropFirst(4))))
                i += 1
            } else if trimmed.hasPrefix("## ") {
                result.append(.heading(id: i, level: 2, text: String(trimmed.dropFirst(3))))
                i += 1
            } else if trimmed.hasPrefix("# ") {
                result.append(.heading(id: i, level: 1, text: String(trimmed.dropFirst(2))))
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
                case .heading(_, let level, let content):
                    Text(inline(content))
                        .font(headingFont(level))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, level == 1 ? 10 : 8)
                        .padding(.bottom, 1)
                        .textSelection(.enabled)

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
