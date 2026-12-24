// Central observable state: daemon connection, live status, meetings list.
// Subscribes to /v1/events (SSE) and falls back to 2s polling if the stream drops.
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

enum SidebarFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unsynced = "Unsynced"
    case failed = "Failed"
    var id: String { rawValue }
}

enum DetailTab: String, CaseIterable, Identifiable {
    case summary = "Summary"
    case transcript = "Transcript"
    case notes = "My Notes"
    var id: String { rawValue }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case destinations = "Destinations"
    case health = "System Health"
    var id: String { rawValue }
}

@MainActor
final class AppState: ObservableObject {
    @Published var client: DaemonClient?
    @Published var daemonUp = false
    @Published var status: DaemonStatus?
    @Published var meetings: [Meeting] = []
    @Published var folders: [MeetingFolder] = []
    @Published var t3Projects: [T3ProjectInfo] = []
    @Published var selectedMeetingID: String?
    @Published var selectedFolderFilter: String? = nil   // nil = all, "__unfiled__", or folder id
    @Published var detail: Meeting?                 // full detail for selection
    @Published var integrations: IntegrationsResponse?
    @Published var integrationsChanges = 0          // bumps on each integrations_changed event
    @Published var calendars: CalendarsResponse?
    @Published var calendarsChanges = 0             // bumps on each calendars_changed event
    @Published var doctorChecks: [DoctorCheck] = []
    @Published var elapsedSec: Int = 0
    @Published var lastError: String?
    @Published var searchQuery: String = ""
    @Published var stopping = false
    @Published var sendingToT3MeetingID: String?
    @Published var calendarAuthorized = CalendarHelper.shared.isAuthorized
    @Published var scanningRecommendations = false
    @Published var showAutoCategorizeSheet = false
    @Published var liveTranscript: LiveTranscript?
    @Published var activeDetailTab: DetailTab = .summary
    @Published var activeSettingsTab: SettingsTab = .destinations
    @Published var sidebarFilter: SidebarFilter = .all
    @Published var showCommandPalette = false
    @Published var showShortcutsHelp = false
    @Published var focusSearchNonce = 0
    @Published var editTriggerNonce = 0
    @Published var renameTriggerNonce = 0
    @Published var pendingRenameMeetingID: String?
    @Published var toastMessage: String?
    /// Set by MenuBarLabel, which has access to SwiftUI's openWindow action.
    var openMainWindow: (() -> Void)?
    /// Weak handle to the Settings window so shortcuts route cleanly to the active window.
    weak var settingsWindow: NSWindow?

    var isSettingsKeyWindow: Bool {
        guard let settingsWindow else { return false }
        return NSApp.keyWindow === settingsWindow
    }

    private var eventTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var bootstrapped = false
    private var hasAutoSelectedInitial = false
    private var attemptedRecommendIDs = Set<String>()
    private var attemptedCalendarIDs = Set<String>()

    init() {
        // MenuBarExtra content views only appear when clicked, so kick the
        // connection off at construction — the badge must be live immediately.
        bootstrap()
    }

    var isRecording: Bool { status?.recording ?? false }
    var isProcessing: Bool { status?.activeJob != nil }
    var recordingMeetingID: String? { status?.session?.meetingId }

    var elapsedString: String {
        let m = elapsedSec / 60, s = elapsedSec % 60
        return m >= 60 ? String(format: "%d:%02d:%02d", m / 60, m % 60, s)
                       : String(format: "%d:%02d", m, s)
    }

    // MARK: bootstrap

    func bootstrap() {
        if bootstrapped { return }
        bootstrapped = true
        connect()
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                if !self.daemonUp { self.connect() }
                else if self.eventTask == nil {
                    // The stream dropped (sleep, network change): resync and reopen it.
                    await self.refreshStatus()
                    guard self.daemonUp else { continue }
                    await self.refreshMeetings()
                    await self.refreshFolders()
                    await self.refreshDetail()
                    await self.refreshLiveTranscript()
                    self.startEventStream()
                }
            }
        }
    }

    func connect() {
        guard let c = DaemonClient.discover() else {
            daemonUp = false
            return
        }
        client = c
        Task {
            do {
                status = try await c.status()
                daemonUp = true
                lastError = nil
                await refreshMeetings()
                await refreshFolders()
                await refreshT3Projects()
                await refreshIntegrations()
                await refreshCalendars()
                startEventStream()
            } catch {
                daemonUp = false
            }
        }
    }

    /// Try to get scribed running: kickstart the LaunchAgent if installed,
    /// otherwise spawn `scribed serve` directly (unbundled personal build).
    func startDaemon() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let script = """
        launchctl kickstart -k gui/$(id -u)/com.meetingscribe.scribed 2>/dev/null || \
        PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" \
        nohup "\(home)/.local/bin/scribed" serve >> "\(home)/.local/state/meeting-scribe/scribed.log" 2>&1 &
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script]
        try? p.run()
        Task {
            try? await Task.sleep(for: .seconds(2))
            connect()
        }
    }

    // MARK: event stream

    private func startEventStream() {
        eventTask?.cancel()
        guard let c = client else { return }
        eventTask = Task { [weak self] in
            do {
                for try await event in c.events() {
                    guard let self else { return }
                    self.handle(event)
                }
            } catch {}
            // Stream ended/failed: the bootstrap loop reconnects. A cancelled task was replaced, so leave the new one.
            if !Task.isCancelled { self?.eventTask = nil }
        }
    }

    private func handle(_ e: SSEEvent) {
        switch e.type {
        case "tick":
            elapsedSec = e.data["elapsed_sec"] as? Int ?? elapsedSec
        case "recording_started", "recording_stopped":
            elapsedSec = 0
            liveTranscript = nil
            Task { await refreshStatus(); await refreshMeetings(); await refreshLiveTranscript() }
        case "live_transcript":
            Task { await refreshLiveTranscript() }
        case "job_progress":
            Task { await refreshStatus() }
            if let mid = e.data["meeting_id"] as? String, let phase = e.data["phase"] as? String,
               let idx = meetings.firstIndex(where: { $0.id == mid }) {
                meetings[idx].status = phase
            }
        case "meeting_updated", "output_pushed":
            Task {
                await refreshMeetings()
                let mid = e.data["meeting_id"] as? String
                let status = e.data["status"] as? String
                if status == "done", let mid, mid != "*",
                   let finished = meetings.first(where: { $0.id == mid }) {
                    await syncCalendarAndRecommendIfNeeded(finished)
                }
                if mid == "*" || (mid != nil && mid == selectedMeetingID) {
                    await refreshDetail()
                }
            }
        case "folders_changed":
            Task {
                attemptedRecommendIDs.removeAll()
                await refreshFolders()
                await refreshMeetings()
                await refreshDetail()
            }
        case "integrations_changed":
            Task {
                await refreshIntegrations()
                integrationsChanges += 1
            }
        case "calendars_changed":
            Task {
                await refreshCalendars()
                calendarsChanges += 1
            }
        case "hello":
            Task { await refreshStatus(); await refreshLiveTranscript() }
        default:
            break
        }
    }

    // MARK: refreshers

    func refreshStatus() async {
        guard let c = client else { return }
        do {
            status = try await c.status()
            daemonUp = true
            if let s = status?.session?.elapsedSec { elapsedSec = s }
        } catch {
            daemonUp = false
        }
    }

    func refreshMeetings() async {
        guard let c = client else { return }
        if let m = try? await c.meetings(query: searchQuery.isEmpty ? nil : searchQuery) {
            meetings = m
            if !hasAutoSelectedInitial && selectedMeetingID == nil && !isRecording && searchQuery.isEmpty,
               let first = m.first {
                hasAutoSelectedInitial = true
                selectedMeetingID = first.id
                await refreshDetail()
            }
        }
    }

    func refreshFolders() async {
        guard let c = client else { return }
        if let list = try? await c.folders() {
            folders = list
            if let filter = selectedFolderFilter, filter != "__unfiled__",
               !list.contains(where: { $0.id == filter }) {
                selectedFolderFilter = nil
            }
        }
    }

    func refreshT3Projects() async {
        guard let c = client else { return }
        if let list = try? await c.t3Projects() {
            t3Projects = list
        }
    }

    func refreshDetail() async {
        guard let c = client, let id = selectedMeetingID else { detail = nil; return }
        detail = try? await c.meeting(id)
        if let m = detail {
            await syncCalendarAndRecommendIfNeeded(m)
        }
    }

    func refreshLiveTranscript() async {
        guard let c = client else { return }
        liveTranscript = try? await c.liveTranscript()
    }

    func refreshIntegrations() async {
        guard let c = client else { return }
        integrations = try? await c.integrations()
    }

    func refreshCalendars() async {
        guard let c = client else { return }
        calendars = try? await c.calendars()
    }

    func refreshDoctor() async {
        guard let c = client else { return }
        doctorChecks = (try? await c.doctor()) ?? []
    }

    // MARK: actions

    /// `hint` is appended only if the operation fails — guidance we suspect is
    /// relevant but can't confirm, so it never fires on a working setup.
    private func run(_ label: String, hint: String? = nil,
                     _ op: @escaping () async throws -> Void) {
        Task {
            do {
                try await op()
                lastError = nil
            } catch {
                var msg = "\(label): \(error.localizedDescription)"
                if let hint { msg += "\n\n" + hint }
                lastError = msg
            }
            await refreshStatus()
            await refreshMeetings()
        }
    }

    static let screenRecordingHint = """
        Meeting Scribe itself does not have Screen Recording permission, which \
        may be the cause. Approve the system prompt, or grant it under System \
        Settings > Privacy & Security > Screen Recording. macOS only applies \
        the answer to processes started afterwards, so quit and relaunch \
        Meeting Scribe and restart the background service. If scribed runs \
        under launchd it holds its own grant — grant the permission to it \
        instead of to this app.
        """

    /// Screen Recording is granted to whichever process TCC holds *responsible*
    /// for `syscap`. That is this app only when the app spawned scribed itself
    /// (`startDaemon()`'s fallback branch); with the LaunchAgent installed the
    /// daemon is a child of launchd and carries its own grant, which we cannot
    /// see from here. So this is a nudge, never a gate: raise the system prompt
    /// if *we* lack the grant, then let /v1/start be the judge. Blocking on our
    /// own preflight would lock out every working launchd setup.
    ///
    /// Returns whether this app holds the grant — used only to decide if the
    /// permission hint is worth attaching to a failure.
    private func nudgeScreenRecordingAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        // Shows the system prompt; the answer lands too late for this attempt.
        return CGRequestScreenCaptureAccess()
    }

    func startRecording() {
        let granted = nudgeScreenRecordingAccess()
        run("start", hint: granted ? nil : Self.screenRecordingHint) { [self] in
            try await client?.start()
        }
    }

    /// Live notes not yet sent to the daemon; flushed before Stop so the last line isn't lost.
    var pendingSessionNotes: String?

    func flushSessionNotes() async {
        guard let text = pendingSessionNotes else { return }
        pendingSessionNotes = nil
        try? await client?.saveSessionNotes(text)
    }

    func stopRecording() {
        stopping = true
        run("stop") { [self] in
            defer { stopping = false }
            await flushSessionNotes()
            try await client?.stop()
        }
    }
    func push(_ id: String, target: String) { run("push \(target)") { [self] in try await client?.push(id, target: target) } }
    func reprocess(_ id: String, reuseTranscript: Bool = false) {
        run("reprocess") { [self] in try await client?.reprocess(id, reuseTranscript: reuseTranscript) }
    }
    func deleteMeeting(_ id: String, deleteFiles: Bool) {
        run("delete") { [self] in
            try await client?.delete(id, deleteFiles: deleteFiles)
            if selectedMeetingID == id { selectedMeetingID = nil; detail = nil }
        }
    }

    func saveNotes(meetingID: String, text: String) {
        Task { try? await client?.saveNotes(meetingID, notes: text) }
    }

    func renameMeeting(_ id: String, title: String) {
        run("rename") { [self] in
            try await client?.updateMeeting(id, title: title)
            await refreshDetail()
        }
    }

    func saveSummary(_ id: String, text: String) {
        run("save summary") { [self] in
            try await client?.updateMeeting(id, summaryMd: text)
            await refreshDetail()
        }
    }

    func folder(for meeting: Meeting) -> MeetingFolder? {
        guard let fid = meeting.folderId else { return nil }
        return folders.first { $0.id == fid }
    }

    func suggestedFolder(for meeting: Meeting) -> MeetingFolder? {
        guard meeting.folderId == nil, let fid = meeting.suggestedFolderId else { return nil }
        return folders.first { $0.id == fid }
    }

    func connectCalendar() {
        Task {
            let granted = await CalendarHelper.shared.requestAccess()
            calendarAuthorized = granted
            if granted {
                showToast("Calendar connected")
                await scanUnfiledRecommendations()
            } else {
                showToast("Calendar permission not granted")
            }
        }
    }

    /// Attaches calendar context (if authorized) and fetches a folder suggestion for an unfiled meeting.
    func syncCalendarAndRecommendIfNeeded(_ meeting: Meeting) async {
        guard let c = client, !meeting.isProcessing, meeting.status != "recording" else { return }

        // 1. Attach Apple Calendar event once if authorized and not yet saved.
        if calendarAuthorized, meeting.calendar == nil, !attemptedCalendarIDs.contains(meeting.id) {
            attemptedCalendarIDs.insert(meeting.id)
            if let start = meetingDate(meeting),
               let ev = CalendarHelper.shared.matchingEvent(startedAt: start, durationSec: meeting.durationSec) {
                if let updated = try? await c.saveCalendarEvent(meeting.id, event: ev) {
                    if selectedMeetingID == meeting.id { detail = updated }
                    await refreshMeetings()
                    return
                }
            }
        }

        // 2. Ask daemon for a folder suggestion if unfiled, not dismissed, and folders exist.
        guard meeting.folderId == nil,
              meeting.suggestedFolderId == nil,
              meeting.suggestionDismissed != 1,
              !folders.isEmpty,
              !attemptedRecommendIDs.contains(meeting.id)
        else { return }

        attemptedRecommendIDs.insert(meeting.id)
        if let updated = try? await c.recommendFolder(meeting.id, useLLM: true, force: false) {
            if selectedMeetingID == meeting.id { detail = updated }
            await refreshMeetings()
        }
    }

    func recommendFolderNow(_ meeting: Meeting) {
        Task {
            guard let c = client else { return }
            if calendarAuthorized, meeting.calendar == nil, let start = meetingDate(meeting),
               let ev = CalendarHelper.shared.matchingEvent(startedAt: start, durationSec: meeting.durationSec) {
                _ = try? await c.saveCalendarEvent(meeting.id, event: ev)
            }
            do {
                let updated = try await c.recommendFolder(meeting.id, useLLM: true, force: true)
                if selectedMeetingID == meeting.id { detail = updated }
                await refreshMeetings()
                if let f = suggestedFolder(for: updated) {
                    showToast("Suggested: \(f.name)")
                } else {
                    showToast("No strong folder match found")
                }
            } catch {
                lastError = "Suggest folder: \(error.localizedDescription)"
            }
        }
    }

    func dismissSuggestedFolder(_ meeting: Meeting) {
        Task {
            do {
                try await client?.dismissSuggestion(meeting.id)
                await refreshMeetings()
                if selectedMeetingID == meeting.id {
                    detail?.suggestedFolderId = nil
                    detail?.suggestedFolderReason = nil
                    detail?.suggestionDismissed = 1
                }
            } catch {
                lastError = "Dismiss suggestion: \(error.localizedDescription)"
            }
        }
    }

    func scanUnfiledRecommendations() async {
        guard let c = client, !scanningRecommendations else { return }
        scanningRecommendations = true
        defer { scanningRecommendations = false }
        attemptedCalendarIDs.removeAll()
        attemptedRecommendIDs.removeAll()

        // Enrich from server-side calendars (Spark Desktop, Google Calendar, Microsoft Outlook).
        _ = try? await c.syncCalendars(limit: 40, force: false)

        // Also enrich from Apple Calendar (EventKit) if authorized.
        if calendarAuthorized {
            for m in meetings.prefix(40) where m.calendar == nil {
                if let start = meetingDate(m),
                   let ev = CalendarHelper.shared.matchingEvent(startedAt: start, durationSec: m.durationSec) {
                    _ = try? await c.saveCalendarEvent(m.id, event: ev)
                }
            }
        }

        // Score any remaining unfiled meetings with deterministic signals.
        if !folders.isEmpty {
            for m in meetings.prefix(25) where m.folderId == nil && m.suggestionDismissed != 1 && !m.isProcessing {
                _ = try? await c.recommendFolder(m.id, useLLM: false, force: false)
            }
        }

        await refreshMeetings()
        await refreshDetail()
    }

    func t3ProjectLabel(for meeting: Meeting) -> String {
        if let p = folder(for: meeting)?.t3Project, !p.isEmpty {
            return t3ProjectDisplayName(for: p)
        }
        return t3ProjectDisplayName(for: integrations?.t3code?.defaultProject)
    }

    func t3ProjectDisplayName(for pathOrID: String?) -> String {
        let trimmed = (pathOrID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            if let match = t3Projects.first(where: {
                $0.workspaceRoot == trimmed || $0.workspaceRoot == expanded || $0.id == trimmed
            }) {
                return match.title
            }
        }
        return shortProjectName(pathOrID)
    }

    var unfiledDoneCount: Int {
        meetings.filter { $0.folderId == nil && $0.status == "done" }.count
    }

    func createFolder(name: String, t3Project: String?, assignToMeetingID: String? = nil) {
        run("create folder") { [self] in
            guard let folder = try await client?.createFolder(name: name, t3Project: t3Project) else { return }
            if let mid = assignToMeetingID {
                try await client?.setMeetingFolder(mid, folderID: folder.id)
                await refreshDetail()
            }
            await refreshFolders()
            showToast(assignToMeetingID != nil ? "Moved to \(folder.name)" : "Created \(folder.name)")
        }
    }

    func updateFolder(_ id: String, name: String, t3Project: String?) {
        run("update folder") { [self] in
            _ = try await client?.updateFolder(id, name: name, t3Project: .some(t3Project))
            await refreshFolders()
            showToast("Updated \(name)")
        }
    }

    func deleteFolder(_ id: String) {
        run("delete folder") { [self] in
            try await client?.deleteFolder(id)
            if selectedFolderFilter == id { selectedFolderFilter = nil }
            await refreshFolders()
            await refreshDetail()
            showToast("Deleted folder")
        }
    }

    func setMeetingFolder(_ meetingID: String, folderID: String?) {
        run("move to folder") { [self] in
            try await client?.setMeetingFolder(meetingID, folderID: folderID)
            await refreshFolders()
            await refreshDetail()
            if let fid = folderID, let f = folders.first(where: { $0.id == fid }) {
                showToast("Moved to \(f.name)")
            } else {
                showToast("Removed from folder")
            }
        }
    }

    var googleNeedsReconnect: Bool {
        daemonUp && integrations?.google.needsReconnect == true
    }

    func reconnectGoogle() {
        Task {
            do {
                try await client?.connectGoogle()
                showToast("Finish signing in to Google in your browser")
            } catch {
                lastError = "Reconnect Google: \(error.localizedDescription)"
            }
        }
    }

    func openT3CodeURL(_ urlString: String) {
        guard let url = t3AppURL(from: urlString) ?? URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    func sendToT3Code(_ meeting: Meeting, projectOverride: String? = nil) {
        guard sendingToT3MeetingID == nil else { return }
        sendingToT3MeetingID = meeting.id
        Task {
            defer { sendingToT3MeetingID = nil }
            do {
                guard let result = try await client?.sendToT3Code(meeting.id, project: projectOverride) else { return }
                lastError = nil
                await refreshMeetings()
                await refreshDetail()
                if let target = result.appUrl ?? result.url {
                    openT3CodeURL(target)
                }
                showToast("Opened in T3 Code (\(shortProjectName(result.project)))")
            } catch {
                lastError = "Send to T3 Code: \(error.localizedDescription)"
            }
        }
    }

    func revealInFinder(_ meeting: Meeting) {
        guard let base = meeting.basePath else { return }
        let dir = (base as NSString).deletingLastPathComponent
        // Mic-only meetings have no system channel; select whichever file exists.
        let file = [".system.wav", ".mic.wav", ".system.flac", ".mic.flac", ".transcript.txt"].map { base + $0 }
            .first { FileManager.default.fileExists(atPath: $0) }
        NSWorkspace.shared.selectFile(file, inFileViewerRootedAtPath: dir)
    }

    func copyTranscriptPath(_ meeting: Meeting) {
        guard let base = meeting.basePath else { return }
        copyText(base + ".transcript.txt", label: "Transcript Path")
    }

    // MARK: Navigation & copy helpers

    func visibleMeetings(for filter: SidebarFilter? = nil) -> [Meeting] {
        let folderScoped: [Meeting] = {
            guard let f = selectedFolderFilter else { return meetings }
            if f == "__unfiled__" { return meetings.filter { $0.folderId == nil } }
            return meetings.filter { $0.folderId == f }
        }()
        switch filter ?? sidebarFilter {
        case .all:
            return folderScoped
        case .unsynced:
            return folderScoped.filter { m in
                let cloud = (m.outputs ?? []).filter {
                    $0.status == "ok" && $0.target != "markdown" && $0.target != "t3code"
                }
                return m.status == "done" && cloud.isEmpty
            }
        case .failed:
            return folderScoped.filter { m in
                m.status == "failed" || (m.outputs ?? []).contains { $0.status == "failed" }
            }
        }
    }

    func selectAdjacentMeeting(delta: Int) {
        let list = visibleMeetings()
        guard !list.isEmpty else { return }
        guard let currentID = selectedMeetingID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            selectedMeetingID = delta >= 0 ? list.first?.id : list.last?.id
            return
        }
        let next = min(max(idx + delta, 0), list.count - 1)
        selectedMeetingID = list[next].id
    }

    func selectAdjacentDetailTab(delta: Int) {
        let tabs = DetailTab.allCases
        guard let idx = tabs.firstIndex(of: activeDetailTab) else { return }
        let next = min(max(idx + delta, 0), tabs.count - 1)
        activeDetailTab = tabs[next]
    }

    func selectAdjacentSettingsTab(delta: Int) {
        let tabs = SettingsTab.allCases
        guard let idx = tabs.firstIndex(of: activeSettingsTab) else { return }
        let next = min(max(idx + delta, 0), tabs.count - 1)
        activeSettingsTab = tabs[next]
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    func copyText(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("Copied \(label)")
    }

    func activeTabCopyPayload() -> (text: String, label: String)? {
        guard let m = detail else { return nil }
        switch activeDetailTab {
        case .summary:
            guard let s = m.summaryMd, !s.isEmpty else { return nil }
            return (s, "Summary")
        case .notes:
            guard let n = m.userNotes, !n.isEmpty else { return nil }
            return (n, "My Notes")
        case .transcript:
            guard let t = m.transcript, !t.isEmpty else { return nil }
            return (t, "Transcript")
        }
    }

    func copyActiveTab() {
        guard let payload = activeTabCopyPayload() else { return }
        copyText(payload.text, label: payload.label)
    }

    func startRenaming(_ meeting: Meeting) {
        if selectedMeetingID == meeting.id && detail?.id == meeting.id {
            renameTriggerNonce += 1
        } else {
            pendingRenameMeetingID = meeting.id
            selectedMeetingID = meeting.id
        }
    }

    func copyMeetingSection(_ meeting: Meeting, matching keyword: String, label: String) {
        guard let summary = meeting.summaryMd,
              let body = markdownSectionBody(in: summary, matching: keyword) else {
            showToast("No \(label) section in this meeting")
            return
        }
        copyText(body, label: label)
    }

    func copySection(matching keyword: String, label: String) {
        guard let m = detail else { return }
        copyMeetingSection(m, matching: keyword, label: label)
    }
}
