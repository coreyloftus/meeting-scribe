// HTTP + SSE client for the scribed daemon. Discovery mirrors the CLI:
// ~/.local/state/meeting-scribe/daemon.json (host/port) + daemon.token (bearer).
import Foundation

// MARK: - Models (decoded with convertFromSnakeCase)

struct SessionInfo: Codable, Equatable {
    var meetingId: String
    var startedAt: String?
    var elapsedSec: Int?
}

struct JobInfo: Codable, Equatable, Identifiable {
    var id: Int
    var type: String
    var meetingId: String
    var status: String
    var phase: String?
    var error: String?
}

struct DaemonStatus: Codable, Equatable {
    var recording: Bool
    var session: SessionInfo?
    var activeJob: JobInfo?
    var daemonVersion: String
}

struct OutputRow: Codable, Equatable, Identifiable {
    var id: Int
    var target: String
    var status: String        // ok | failed
    var url: String?
    var detail: String?
    var createdAt: String
}

struct CalendarAttendeeInfo: Codable, Equatable, Hashable {
    var name: String
    var email: String
}

struct CalendarEventInfo: Codable, Equatable, Hashable {
    var title: String
    var calendarName: String
    var start: String?
    var end: String?
    var attendees: [CalendarAttendeeInfo]
}

struct Meeting: Codable, Equatable, Identifiable {
    var id: String
    var basePath: String?
    var startedAt: String?
    var endedAt: String?
    var status: String
    var title: String?
    var slug: String?
    var durationSec: Int?
    var summaryMd: String?
    var summaryEdited: Int?    // 1 = the user edited the summary
    var error: String?
    var folderId: String?
    var calendar: CalendarEventInfo?
    var suggestedFolderId: String?
    var suggestedFolderReason: String?
    var suggestedFolderConfidence: Double?
    var suggestionDismissed: Int?
    var outputs: [OutputRow]?
    var transcript: String?    // detail endpoint only
    var userNotes: String?     // detail endpoint only

    var displayTitle: String { title ?? id }
    var isProcessing: Bool {
        ["queued", "transcribing", "summarizing", "writing_outputs"].contains(status)
    }
    var canSendToT3: Bool {
        !isProcessing && (!(transcript ?? "").isEmpty || !(summaryMd ?? "").isEmpty)
    }
}

struct MeetingFolder: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var name: String
    var t3Project: String?
    var meetingCount: Int?
}

struct T3CodeLaunchResult: Codable, Equatable {
    var threadId: String
    var projectId: String?
    var project: String
    var title: String?
    var url: String?
    var appUrl: String?
}

struct T3ProjectInfo: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var title: String
    var workspaceRoot: String
    var pinned: Bool
    var isScratch: Bool
}

struct BulkPlanMeeting: Codable, Equatable, Identifiable {
    var meetingId: String
    var meetingTitle: String
    var startedAt: String?
    var reason: String
    var confidence: Double
    var id: String { meetingId }
}

struct BulkPlanFolder: Codable, Equatable, Identifiable {
    var key: String
    var existingId: String?
    var name: String
    var t3Project: String?
    var meetings: [BulkPlanMeeting]
    var id: String { key }
}

struct BulkCategorizePlan: Codable, Equatable {
    var folders: [BulkPlanFolder]
    var unassignedCount: Int
    var totalUnfiled: Int
    var source: String
}

struct BulkApplyResult: Codable, Equatable {
    var createdFolders: Int
    var movedMeetings: Int
}

struct CalendarAccountInfo: Codable, Equatable, Identifiable {
    var id: String
    var email: String
}

struct SparkCalendarStatus: Codable, Equatable {
    var detected: Bool
    var enabled: Bool
    var dbPath: String
    var accountCount: Int
    var calendarCount: Int
}

struct OAuthCalendarStatus: Codable, Equatable {
    var clientConfigured: Bool
    var connecting: Bool
    var error: String?
    var accounts: [CalendarAccountInfo]
}

struct CalendarsResponse: Codable, Equatable {
    var spark: SparkCalendarStatus
    var google: OAuthCalendarStatus
    var microsoft: OAuthCalendarStatus
}

struct CalendarSyncResult: Codable, Equatable {
    var enriched: Int
    var suggested: Int
}

struct IntegrationInfo: Codable, Equatable, Identifiable {
    var key: String
    var label: String
    var enabled: Bool
    var configured: Bool
    var id: String { key }
}

struct IntegrationsResponse: Codable, Equatable {
    struct GoogleInfo: Codable, Equatable {
        var connected: Bool
        var needsReconnect: Bool?
        var clientConfigured: Bool
        var connecting: Bool?
        var error: String?
    }
    struct NotionInfo: Codable, Equatable {
        var connected: Bool
        var workspaceName: String
        var databaseId: String
        var oauthAvailable: Bool
    }
    struct T3CodeInfo: Codable, Equatable {
        var available: Bool
        var cli: String
        var defaultProject: String
    }
    var outputs: [IntegrationInfo]
    var google: GoogleInfo
    var notion: NotionInfo
    var t3code: T3CodeInfo?
}

struct NotionDatabase: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var title: String
    var titleProperty: String
    var dateProperty: String
}

struct DoctorCheck: Codable, Equatable, Identifiable {
    var key: String
    var ok: Bool
    var detail: String
    var id: String { key }
}

struct LiveLine: Codable, Equatable, Identifiable {
    var startMs: Int
    var speaker: String
    var text: String
    var id: String { "\(startMs)-\(speaker)" }

    var timestamp: String {
        let s = startMs / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct LiveTranscript: Codable, Equatable {
    var meetingId: String?
    var state: String          // off | loading | running | failed
    var error: String?
    var lines: [LiveLine]
}

struct SSEEvent {
    var type: String
    var data: [String: Any]
}

// MARK: - Client

enum DaemonError: LocalizedError {
    case notDiscovered
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notDiscovered: return "scribed daemon not found — is it running?"
        case .http(let code, let detail): return "daemon error \(code): \(detail)"
        }
    }
}

struct DaemonClient {
    var baseURL: URL
    var token: String

    static var stateDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/meeting-scribe")
    }

    static func discover() -> DaemonClient? {
        let dir = stateDir
        guard
            let info = try? Data(contentsOf: dir.appendingPathComponent("daemon.json")),
            let obj = try? JSONSerialization.jsonObject(with: info) as? [String: Any],
            let host = obj["host"] as? String,
            let port = obj["port"] as? Int,
            let token = try? String(contentsOf: dir.appendingPathComponent("daemon.token"),
                                    encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !token.isEmpty,
            let url = URL(string: "http://\(host):\(port)")
        else { return nil }
        return DaemonClient(baseURL: url, token: token)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    /// `.urlQueryAllowed` keeps `&`, `+`, `=` and `#`, which break a query value.
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=#?")
        return set
    }()

    private func url(_ path: String, query: [String: String] = [:]) -> URL {
        let url = baseURL.appendingPathComponent(path)
        guard !query.isEmpty, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        comps.percentEncodedQuery = query.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? "")"
        }.joined(separator: "&")
        return comps.url ?? url
    }

    private func request(_ method: String, _ path: String, query: [String: String] = [:],
                         body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Data {
        var req = URLRequest(url: url(path, query: query))
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code < 300 else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"]
            throw DaemonError.http(code, "\(detail ?? String(data: data, encoding: .utf8) ?? "")")
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [String: String] = [:],
                                   as type: T.Type) async throws -> T {
        try Self.decoder.decode(T.self, from: try await request("GET", path, query: query))
    }

    // MARK: endpoints

    func status() async throws -> DaemonStatus {
        try await get("v1/status", as: DaemonStatus.self)
    }

    struct MeetingsEnvelope: Codable { var meetings: [Meeting] }
    func meetings(limit: Int = 200, query: String? = nil) async throws -> [Meeting] {
        var params = ["limit": "\(limit)"]
        if let q = query, !q.isEmpty { params["q"] = q }
        return try await get("v1/meetings", query: params, as: MeetingsEnvelope.self).meetings
    }

    struct MeetingEnvelope: Codable { var meeting: Meeting }
    func meeting(_ id: String) async throws -> Meeting {
        try await get("v1/meetings/\(id)", as: MeetingEnvelope.self).meeting
    }

    func start() async throws { _ = try await request("POST", "v1/start") }
    func stop() async throws { _ = try await request("POST", "v1/stop") }

    func push(_ id: String, target: String) async throws {
        _ = try await request("POST", "v1/meetings/\(id)/push", body: ["target": target])
    }

    func reprocess(_ id: String, reuseTranscript: Bool = false) async throws {
        _ = try await request("POST", "v1/meetings/\(id)/reprocess",
                              body: ["options": ["reuse_transcript": reuseTranscript]])
    }

    func delete(_ id: String, deleteFiles: Bool) async throws {
        _ = try await request("DELETE", "v1/meetings/\(id)", query: ["delete_files": "\(deleteFiles)"])
    }

    func saveNotes(_ id: String, notes: String) async throws {
        _ = try await request("PUT", "v1/meetings/\(id)/notes", body: ["notes": notes])
    }

    func updateMeeting(_ id: String, title: String? = nil, summaryMd: String? = nil) async throws {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let summaryMd { body["summary_md"] = summaryMd }
        _ = try await request("PATCH", "v1/meetings/\(id)", body: body)
    }

    func setMeetingFolder(_ id: String, folderID: String?) async throws {
        let value: Any = folderID ?? NSNull()
        _ = try await request("PATCH", "v1/meetings/\(id)", body: ["folder_id": value])
    }

    struct FoldersEnvelope: Codable { var folders: [MeetingFolder] }
    func folders() async throws -> [MeetingFolder] {
        try await get("v1/folders", as: FoldersEnvelope.self).folders
    }

    struct FolderEnvelope: Codable { var folder: MeetingFolder }
    func createFolder(name: String, t3Project: String?) async throws -> MeetingFolder {
        var body: [String: Any] = ["name": name]
        if let p = t3Project, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["t3_project"] = p
        }
        let data = try await request("POST", "v1/folders", body: body)
        return try Self.decoder.decode(FolderEnvelope.self, from: data).folder
    }

    func updateFolder(_ id: String, name: String? = nil, t3Project: String?? = nil) async throws -> MeetingFolder {
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let t3Project {
            body["t3_project"] = t3Project ?? NSNull()
        }
        let data = try await request("PATCH", "v1/folders/\(id)", body: body)
        return try Self.decoder.decode(FolderEnvelope.self, from: data).folder
    }

    func deleteFolder(_ id: String) async throws {
        _ = try await request("DELETE", "v1/folders/\(id)")
    }

    func sendToT3Code(_ meetingID: String, project: String? = nil) async throws -> T3CodeLaunchResult {
        var body: [String: Any] = [:]
        if let project, !project.isEmpty { body["project"] = project }
        let data = try await request("POST", "v1/meetings/\(meetingID)/t3code", body: body, timeout: 90)
        return try Self.decoder.decode(T3CodeLaunchResult.self, from: data)
    }

    func saveCalendarEvent(_ meetingID: String, event: CalendarEventInfo) async throws -> Meeting {
        var body: [String: Any] = [
            "title": event.title,
            "calendar_name": event.calendarName,
            "attendees": event.attendees.map { ["name": $0.name, "email": $0.email] },
        ]
        if let start = event.start { body["start"] = start }
        if let end = event.end { body["end"] = end }
        let data = try await request("PUT", "v1/meetings/\(meetingID)/calendar", body: body, timeout: 60)
        return try Self.decoder.decode(MeetingEnvelope.self, from: data).meeting
    }

    func recommendFolder(_ meetingID: String, useLLM: Bool = true, force: Bool = false) async throws -> Meeting {
        let data = try await request(
            "POST", "v1/meetings/\(meetingID)/recommend-folder",
            body: ["use_llm": useLLM, "force": force],
            timeout: 60
        )
        return try Self.decoder.decode(MeetingEnvelope.self, from: data).meeting
    }

    func dismissSuggestion(_ meetingID: String) async throws {
        _ = try await request("POST", "v1/meetings/\(meetingID)/dismiss-suggestion")
    }

    struct T3ProjectsEnvelope: Codable { var projects: [T3ProjectInfo] }
    func t3Projects() async throws -> [T3ProjectInfo] {
        try await get("v1/t3code/projects", as: T3ProjectsEnvelope.self).projects
    }

    struct BulkPlanEnvelope: Codable { var plan: BulkCategorizePlan }
    func bulkCategorizePlan(limit: Int = 80) async throws -> BulkCategorizePlan {
        let data = try await request(
            "POST", "v1/folders/auto-categorize/plan",
            body: ["limit": limit],
            timeout: 120
        )
        return try Self.decoder.decode(BulkPlanEnvelope.self, from: data).plan
    }

    func applyBulkCategorize(
        _ folders: [(existingId: String?, name: String, t3Project: String?, meetingIds: [String])]
    ) async throws -> BulkApplyResult {
        let payload: [[String: Any]] = folders.map { f in
            var obj: [String: Any] = [
                "name": f.name,
                "meeting_ids": f.meetingIds,
            ]
            if let existingId = f.existingId { obj["existing_id"] = existingId }
            if let proj = f.t3Project, !proj.isEmpty { obj["t3_project"] = proj }
            return obj
        }
        let data = try await request(
            "POST", "v1/folders/auto-categorize/apply",
            body: ["folders": payload],
            timeout: 60
        )
        return try Self.decoder.decode(BulkApplyResult.self, from: data)
    }

    func calendars() async throws -> CalendarsResponse {
        try await get("v1/calendars", as: CalendarsResponse.self)
    }

    func setSparkCalendar(enabled: Bool) async throws -> CalendarsResponse {
        let data = try await request("PUT", "v1/calendars/spark", body: ["enabled": enabled])
        return try Self.decoder.decode(CalendarsResponse.self, from: data)
    }

    func connectGoogleCalendar() async throws {
        _ = try await request("POST", "v1/calendars/google/connect")
    }

    func disconnectGoogleCalendar(_ accountID: String) async throws {
        _ = try await request("DELETE", "v1/calendars/google/\(accountID)")
    }

    func connectMicrosoftCalendar() async throws {
        _ = try await request("POST", "v1/calendars/microsoft/connect")
    }

    func disconnectMicrosoftCalendar(_ accountID: String) async throws {
        _ = try await request("DELETE", "v1/calendars/microsoft/\(accountID)")
    }

    func syncCalendars(limit: Int = 40, force: Bool = false) async throws -> CalendarSyncResult {
        let data = try await request(
            "POST", "v1/calendars/sync",
            body: ["limit": limit, "force": force],
            timeout: 90
        )
        return try Self.decoder.decode(CalendarSyncResult.self, from: data)
    }

    func saveSessionNotes(_ notes: String) async throws {
        _ = try await request("PUT", "v1/session/notes", body: ["notes": notes])
    }

    func liveTranscript() async throws -> LiveTranscript {
        try await get("v1/session/live-transcript", as: LiveTranscript.self)
    }

    func integrations() async throws -> IntegrationsResponse {
        try await get("v1/integrations", as: IntegrationsResponse.self)
    }

    struct DriveFolder: Codable { var id: String }
    func createDriveFolder() async throws -> String {
        let data = try await request("POST", "v1/integrations/google/folder", timeout: 90)
        return try JSONDecoder().decode(DriveFolder.self, from: data).id
    }

    func connectGoogle() async throws {
        _ = try await request("POST", "v1/integrations/google/connect")
    }

    func connectNotion() async throws {
        _ = try await request("POST", "v1/integrations/notion/connect")
    }

    func disconnectNotion() async throws {
        _ = try await request("POST", "v1/integrations/notion/disconnect")
    }

    struct NotionDatabasesEnvelope: Codable { var databases: [NotionDatabase] }
    func notionDatabases() async throws -> [NotionDatabase] {
        try await get("v1/integrations/notion/databases", as: NotionDatabasesEnvelope.self).databases
    }

    func setNotionDatabase(_ db: NotionDatabase) async throws {
        _ = try await request("PUT", "v1/integrations/notion/database",
                              body: ["id": db.id, "title_property": db.titleProperty,
                                     "date_property": db.dateProperty])
    }

    struct DoctorEnvelope: Codable { var checks: [DoctorCheck] }
    func doctor() async throws -> [DoctorCheck] {
        try await get("v1/doctor", as: DoctorEnvelope.self).checks
    }

    struct ConfigEnvelope: Codable { }
    func getConfigRaw() async throws -> [String: Any] {
        let data = try await request("GET", "v1/config")
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["config"] as? [String: Any] ?? [:]
    }

    func putConfig(_ patch: [String: Any]) async throws {
        _ = try await request("PUT", "v1/config", body: patch)
    }

    // MARK: SSE

    func events() -> AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = URLRequest(url: baseURL.appendingPathComponent("v1/events"))
                    req.timeoutInterval = 3600 * 24
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                        throw DaemonError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, "SSE")
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: ") else { continue }
                        let json = String(line.dropFirst(6))
                        if let data = json.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let type = obj["type"] as? String {
                            continuation.yield(SSEEvent(type: type, data: obj))
                        }
                    }
                    continuation.finish()
                } catch {
                    // A throwing Task keeps its error, so end the stream explicitly or the consumer hangs.
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
