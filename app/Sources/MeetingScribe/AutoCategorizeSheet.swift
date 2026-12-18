// One-time bulk auto-categorization sheet: analyze unfiled meetings, review proposed folders & moves, apply in one click.
import SwiftUI

private struct EditableBulkGroup: Identifiable {
    let id: String
    let existingId: String?
    var name: String
    var t3Project: String
    var enabled: Bool
    var meetings: [EditableBulkMeeting]
}

private struct EditableBulkMeeting: Identifiable {
    let id: String
    let title: String
    let dateLabel: String
    let reason: String
    var selected: Bool
}

struct AutoCategorizeSheet: View {
    @EnvironmentObject var state: AppState
    let onClose: () -> Void

    @State private var loading = false
    @State private var applying = false
    @State private var errorMessage: String?
    @State private var groups: [EditableBulkGroup] = []
    @State private var totalUnfiled = 0
    @State private var unassignedCount = 0

    private var selectedFoldersToCreateCount: Int {
        groups.filter { $0.enabled && $0.existingId == nil && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.meetings.contains(where: \.selected) }.count
    }

    private var selectedMeetingsToMoveCount: Int {
        groups.reduce(0) { acc, g in
            guard g.enabled, !g.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return acc }
            return acc + g.meetings.filter(\.selected).count
        }
    }

    private var nonScratchProjects: [T3ProjectInfo] {
        state.t3Projects.filter { !$0.isScratch }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(Theme.hairline)

            if loading {
                loadingBody
            } else if let errorMessage {
                errorBody(errorMessage)
            } else if groups.isEmpty {
                emptyBody
            } else {
                planBody
            }

            Divider().overlay(Theme.hairline)
            footerBar
        }
        .frame(width: 640, height: 560)
        .background(Theme.canvas)
        .task {
            await state.refreshT3Projects()
            await loadPlan()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.vermilion)
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-Categorize Meetings")
                    .font(Theme.serifTitle(19))
                    .foregroundStyle(Theme.ink)
                Text("Review suggested folders and meeting moves before applying.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.elevatedMuted, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var loadingBody: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
            Text("Analyzing unfiled transcripts…")
                .font(Theme.serifHeading(16))
                .foregroundStyle(Theme.ink)
            Text("Grouping meetings by recurring topics, people, and your T3 Code projects.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBody(_ msg: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 24))
                .foregroundStyle(Theme.amber)
            Text("Could not build a categorization plan")
                .font(Theme.serifHeading(16))
                .foregroundStyle(Theme.ink)
            Text(msg)
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Try Again") { Task { await loadPlan() } }
                .buttonStyle(EditorialSecondaryButtonStyle())
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBody: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 26))
                .foregroundStyle(Theme.sage)
            Text(totalUnfiled == 0 ? "All meetings are already filed" : "No strong groupings found")
                .font(Theme.serifHeading(16))
                .foregroundStyle(Theme.ink)
            Text(totalUnfiled == 0
                 ? "Every completed recording is already assigned to a folder."
                 : "Create a couple of folders first or connect Apple Calendar in Settings to help group your \(totalUnfiled) unfiled meetings.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var planBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach($groups) { $group in
                    groupCard($group)
                }
                if unassignedCount > 0 {
                    Text("\(unassignedCount) \(unassignedCount == 1 ? "meeting was" : "meetings were") left unfiled because no single folder clearly fit.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkTertiary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(20)
        }
    }

    private func groupCard(_ group: Binding<EditableBulkGroup>) -> some View {
        let g = group.wrappedValue
        let checkedCount = g.meetings.filter(\.selected).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Toggle("", isOn: group.enabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                if g.existingId != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.vermilion)
                        Text(g.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("Existing")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.inkSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.elevatedMuted, in: Capsule())
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.vermilion)
                        TextField("Folder name", text: group.name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .frame(maxWidth: 200)
                        Text("New")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.vermilion)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.vermilionSoft, in: Capsule())
                    }
                }

                Spacer(minLength: 6)

                projectMenu(for: group)

                Text("\(checkedCount)/\(g.meetings.count)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkTertiary)
            }

            if g.enabled {
                Divider().overlay(Theme.hairline)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(group.meetings) { $item in
                        HStack(alignment: .top, spacing: 8) {
                            Toggle("", isOn: $item.selected)
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(item.selected ? Theme.ink : Theme.inkTertiary)
                                        .lineLimit(1)
                                    if !item.dateLabel.isEmpty {
                                        Text(item.dateLabel)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(Theme.inkTertiary)
                                    }
                                }
                                Text(item.reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(14)
        .editorialCard(cornerRadius: 11)
        .opacity(g.enabled ? 1 : 0.6)
    }

    private func projectMenu(for group: Binding<EditableBulkGroup>) -> some View {
        let current = group.wrappedValue.t3Project
        let label = current.isEmpty ? "Default T3" : state.t3ProjectDisplayName(for: current)
        return Menu {
            Button("Default project") { group.wrappedValue.t3Project = "" }
            if !nonScratchProjects.isEmpty {
                Divider()
                ForEach(nonScratchProjects) { proj in
                    Button {
                        group.wrappedValue.t3Project = proj.workspaceRoot
                    } label: {
                        if current == proj.workspaceRoot {
                            Label(proj.title, systemImage: "checkmark")
                        } else {
                            Text(proj.title)
                        }
                    }
                }
            }
            Divider()
            Button("Choose Folder…") {
                if let path = pickDirectoryPath(title: "Choose T3 Code Project", initialPath: current) {
                    group.wrappedValue.t3Project = path
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9.5))
                    .foregroundStyle(current.isEmpty ? Theme.inkTertiary : Theme.vermilion)
                Text(label)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Theme.elevatedMuted, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("T3 Code project for this folder")
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if !loading && !groups.isEmpty {
                let fPart = selectedFoldersToCreateCount > 0
                    ? "Create \(selectedFoldersToCreateCount) \(selectedFoldersToCreateCount == 1 ? "folder" : "folders"), move "
                    : "Move "
                Text("\(fPart)\(selectedMeetingsToMoveCount) \(selectedMeetingsToMoveCount == 1 ? "meeting" : "meetings")")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            if !loading {
                Button("Re-analyze") { Task { await loadPlan() } }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .disabled(applying)
            }
            Button("Cancel") { onClose() }
                .buttonStyle(EditorialSecondaryButtonStyle())
                .disabled(applying)
            Button(applying ? "Applying…" : "Apply Plan") {
                Task { await applyPlan() }
            }
            .buttonStyle(EditorialPrimaryButtonStyle())
            .disabled(loading || applying || selectedMeetingsToMoveCount == 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Theme.sidebar.opacity(0.6))
    }

    private func cleanTitle(_ raw: String) -> String {
        var t = raw
        if t.count > 11, t.prefix(10).allSatisfy({ $0.isNumber || $0 == "-" }), t.dropFirst(10).first == " " {
            t = String(t.dropFirst(11))
        }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private func loadPlan() async {
        guard let client = state.client else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }

        // Enrich unfiled meetings with calendar metadata first if Calendar is authorized.
        if state.calendarAuthorized {
            for m in state.meetings.prefix(50) where m.folderId == nil && m.calendar == nil {
                if let start = meetingDate(m),
                   let ev = CalendarHelper.shared.matchingEvent(startedAt: start, durationSec: m.durationSec) {
                    _ = try? await client.saveCalendarEvent(m.id, event: ev)
                }
            }
        }

        do {
            let plan = try await client.bulkCategorizePlan(limit: 80)
            totalUnfiled = plan.totalUnfiled
            unassignedCount = plan.unassignedCount
            groups = plan.folders.map { f in
                EditableBulkGroup(
                    id: f.key,
                    existingId: f.existingId,
                    name: f.name,
                    t3Project: f.t3Project ?? "",
                    enabled: true,
                    meetings: f.meetings.map { m in
                        EditableBulkMeeting(
                            id: m.meetingId,
                            title: cleanTitle(m.meetingTitle),
                            dateLabel: String((m.startedAt ?? m.meetingId).prefix(10)),
                            reason: m.reason,
                            selected: true
                        )
                    }
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyPlan() async {
        guard let client = state.client else { return }
        applying = true
        defer { applying = false }
        let payload: [(existingId: String?, name: String, t3Project: String?, meetingIds: [String])] = groups.compactMap { g in
            guard g.enabled else { return nil }
            let trimmedName = g.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let ids = g.meetings.filter(\.selected).map(\.id)
            guard !trimmedName.isEmpty, !ids.isEmpty else { return nil }
            let proj = g.t3Project.trimmingCharacters(in: .whitespacesAndNewlines)
            return (g.existingId, trimmedName, proj.isEmpty ? nil : proj, ids)
        }
        guard !payload.isEmpty else { return }
        do {
            let res = try await client.applyBulkCategorize(payload)
            await state.refreshFolders()
            await state.refreshMeetings()
            await state.refreshDetail()
            state.showToast("Organized \(res.movedMeetings) \(res.movedMeetings == 1 ? "meeting" : "meetings")")
            onClose()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
