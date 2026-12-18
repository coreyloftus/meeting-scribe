// Warm Editorial design tokens, floating glass controls, and shared UI primitives.
import AppKit
import SwiftUI

// MARK: - Adaptive Warm Editorial palette

enum Theme {
    /// Builds a SwiftUI Color that resolves dynamically for macOS Light and Dark mode.
    static func adaptive(light: UInt32, lightAlpha: CGFloat = 1,
                         dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        })
    }

    // Surfaces
    static let canvas        = adaptive(light: 0xFAF9F5, dark: 0x191816)
    static let sidebar       = adaptive(light: 0xF3F0E9, dark: 0x131210)
    static let elevated      = adaptive(light: 0xFFFFFF, dark: 0x22201D)
    static let elevatedMuted = adaptive(light: 0xEFECE4, dark: 0x272420)
    static let activeRow     = adaptive(light: 0xE7E2D7, dark: 0x2D2924)
    static let calloutBg     = adaptive(light: 0xF4EEE2, dark: 0x26211A)
    static let calloutAccent = adaptive(light: 0xC47A2B, dark: 0xE09A48)
    static let hudBg         = adaptive(light: 0x1C1A17, lightAlpha: 0.90, dark: 0x2A2723, darkAlpha: 0.92)
    static let hudText       = Color(nsColor: NSColor(srgbRed: 0.98, green: 0.976, blue: 0.96, alpha: 1))

    // Text
    static let ink           = adaptive(light: 0x1D1C1A, dark: 0xEFECE6)
    static let inkSecondary  = adaptive(light: 0x5D5951, dark: 0xA8A298)
    static let inkTertiary   = adaptive(light: 0x8C877D, dark: 0x726D64)

    // Borders
    static let hairline       = adaptive(light: 0x1D1C1A, lightAlpha: 0.09, dark: 0xF5F0E6, darkAlpha: 0.09)
    static let hairlineStrong = adaptive(light: 0x1D1C1A, lightAlpha: 0.16, dark: 0xF5F0E6, darkAlpha: 0.16)

    // Semantic accents
    static let vermilion        = adaptive(light: 0xC84B31, dark: 0xE05A3F)
    static let vermilionHover   = adaptive(light: 0xD8573C, dark: 0xEC6B51)
    static let vermilionPressed = adaptive(light: 0xA63A24, dark: 0xBA442C)
    static let vermilionSoft    = adaptive(light: 0xC84B31, lightAlpha: 0.11, dark: 0xE05A3F, darkAlpha: 0.16)
    static let sage             = adaptive(light: 0x2F7D57, dark: 0x48A878)
    static let sageSoft         = adaptive(light: 0x2F7D57, lightAlpha: 0.11, dark: 0x48A878, darkAlpha: 0.15)
    static let amber            = adaptive(light: 0xC47A2B, dark: 0xE49D3F)
    static let amberSoft        = adaptive(light: 0xC47A2B, lightAlpha: 0.12, dark: 0xE49D3F, darkAlpha: 0.16)

    // Typography
    static func serifTitle(_ size: CGFloat = 28) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }
    static func serifHeading(_ size: CGFloat = 17) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }
}

// MARK: - Surface & control modifiers

extension View {
    /// Floating Liquid Glass capsule reserved strictly for floating chrome controls.
    @ViewBuilder
    func floatingGlassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
    }

    /// Clean elevated card with a 1px hairline border for inset editors, settings, and banners.
    func editorialCard(cornerRadius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(Theme.elevated, in: shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }

    /// Subtle metadata pill used for status and timestamps.
    func chip() -> some View {
        self.font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Theme.elevatedMuted, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

// MARK: - Button styles

/// Vermilion primary capsule button for Record, Stop, and key CTAs.
struct EditorialPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    var tint: Color = Theme.vermilion
    var hoverTint: Color = Theme.vermilionHover
    var pressedTint: Color = Theme.vermilionPressed

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(fill(pressed: configuration.isPressed)))
            .scaleEffect(hovering && isEnabled && !configuration.isPressed ? 1.02 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private func fill(pressed: Bool) -> Color {
        if pressed { return pressedTint }
        return hovering && isEnabled ? hoverTint : tint
    }
}

/// Quiet capsule button with hairline border for secondary actions (Copy, Edit, Disconnect).
struct EditorialSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isEnabled ? Theme.ink : Theme.inkTertiary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(
                Capsule().fill(configuration.isPressed ? Theme.activeRow
                               : hovering ? Theme.elevatedMuted : Theme.elevated)
            )
            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Compact icon-only capsule button for low-chrome toolbars and headers (pair with `.help(...)`).
struct EditorialIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    var size: CGSize = CGSize(width: 28, height: 26)
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(isEnabled ? (tint ?? Theme.inkSecondary) : Theme.inkTertiary)
            .frame(width: size.width, height: size.height)
            .background(
                Capsule().fill(configuration.isPressed ? Theme.activeRow
                               : hovering ? Theme.elevatedMuted : Theme.elevated)
            )
            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Recording & live indicators

/// Vermilion dot that breathes while recording; still when Reduce Motion is on.
struct RecordingDot: View {
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(Theme.vermilion)
            .frame(width: size, height: size)
            .shadow(color: Theme.vermilion.opacity(0.55), radius: dim ? 2 : 5)
            .opacity(dim ? 0.5 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

/// Subtle animated 5-bar waveform for the floating live recording pill.
struct LiveWaveformBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let heights: [CGFloat] = [5, 12, 8, 14, 6]

    var body: some View {
        if reduceMotion {
            bars(phase: 0)
        } else {
            TimelineView(.periodic(from: .now, by: 0.18)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / 0.18)
                bars(phase: step)
            }
        }
    }

    private func bars(phase: Int) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<heights.count, id: \.self) { i in
                let h = reduceMotion ? heights[i] : heights[(i + phase) % heights.count]
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Theme.vermilion)
                    .frame(width: 2.5, height: h)
                    .animation(.easeInOut(duration: 0.18), value: h)
            }
        }
        .frame(height: 15)
    }
}

// MARK: - Editorial transcript & sync pieces

/// Editorial two-column transcript turn: speaker gutter on left, readable text on right.
struct TranscriptTurnRow: View {
    let speaker: String
    let text: String
    var timestamp: String?
    var showsSpeaker = true

    private var isMe: Bool { speaker == "Me" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                if showsSpeaker {
                    Text(speaker.isEmpty ? "Speaker" : speaker)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isMe ? Theme.vermilion : Theme.inkSecondary)
                }
                if let timestamp {
                    Text(timestamp)
                        .font(.system(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkTertiary)
                }
            }
            .frame(width: 82, alignment: .leading)

            Text(text)
                .font(.system(size: 13.5))
                .lineSpacing(4)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, showsSpeaker ? 4 : 1)
    }
}

/// Compact live transcript card for the side rail during recording.
struct LiveTranscriptCard: View {
    let speaker: String
    let text: String
    let timestamp: String

    private var isMe: Bool { speaker == "Me" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(speaker.isEmpty ? "Speaker" : speaker)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isMe ? Theme.vermilion : Theme.inkSecondary)
                Spacer()
                Text(timestamp)
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkTertiary)
            }
            Text(text)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isMe ? Theme.vermilion.opacity(0.35) : Theme.hairline, lineWidth: 1)
        )
    }
}

/// Tiny monogram badge for synced destinations in sidebar rows.
struct SyncMicroBadge: View {
    let target: String

    private var letter: String {
        switch target {
        case "notion": return "N"
        case "gdocs": return "G"
        case "gdrive": return "D"
        case "markdown": return "M"
        case "t3code": return "T"
        default: return String(target.prefix(1)).uppercased()
        }
    }

    private var label: String {
        switch target {
        case "notion": return "Synced to Notion"
        case "gdocs": return "Synced to Google Docs"
        case "gdrive": return "Saved to Google Drive"
        case "markdown": return "Saved as Markdown"
        case "t3code": return "Sent to T3 Code"
        default: return "Synced to \(target)"
        }
    }

    var body: some View {
        Text(letter)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Theme.inkSecondary)
            .frame(width: 16, height: 16)
            .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
            )
            .help(label)
    }
}

// MARK: - Keycap badge & section copy button

/// Subtle tactile keycap used in the command palette and shortcuts sheet.
struct KbdCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Theme.hairlineStrong, lineWidth: 0.75)
            )
    }
}

/// Quiet icon-only inline copy button aligned with markdown section headings.
struct SectionCopyButton: View {
    let text: String
    let sectionTitle: String
    var onCopied: ((String) -> Void)? = nil
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            onCopied?(sectionTitle)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: copied ? .bold : .medium))
                .foregroundStyle(copied ? Theme.sage : hovering ? Theme.ink : Theme.inkTertiary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(copied ? Theme.sageSoft : hovering ? Theme.elevatedMuted : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(copied ? Theme.sage.opacity(0.28)
                                      : hovering ? Theme.hairline : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: copied)
        .accessibilityLabel("Copy \(sectionTitle)")
        .help(copied ? "Copied \(sectionTitle)" : "Copy \(sectionTitle)")
    }
}

// MARK: - Formatting helpers

/// Extracts the raw markdown section (heading + body) for the first heading matching `keyword`.
func markdownSectionBody(in markdown: String, matching keyword: String) -> String? {
    let lines = markdown.components(separatedBy: "\n")
    let needle = keyword.lowercased()
    var i = 0
    while i < lines.count {
        let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
        if let heading = parseMarkdownHeading(trimmed), heading.title.lowercased().contains(needle) {
            return extractSectionBody(lines: lines, headingIndex: i, level: heading.level)
        }
        i += 1
    }
    return nil
}

/// Parses a `#` / `##` / `###` markdown heading line into its level and clean title.
func parseMarkdownHeading(_ trimmedLine: String) -> (level: Int, title: String)? {
    if trimmedLine.hasPrefix("### ") { return (3, String(trimmedLine.dropFirst(4))) }
    if trimmedLine.hasPrefix("## ") { return (2, String(trimmedLine.dropFirst(3))) }
    if trimmedLine.hasPrefix("# ") { return (1, String(trimmedLine.dropFirst(2))) }
    return nil
}

/// Collects a heading line plus all markdown lines beneath it until the next heading of equal or higher level.
func extractSectionBody(lines: [String], headingIndex: Int, level: Int) -> String? {
    var bodyLines: [String] = []
    var j = headingIndex + 1
    while j < lines.count {
        let cur = lines[j].trimmingCharacters(in: .whitespaces)
        if let next = parseMarkdownHeading(cur), next.level <= level {
            break
        }
        bodyLines.append(lines[j])
        j += 1
    }
    let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return nil }
    let headingLine = lines[headingIndex].trimmingCharacters(in: .whitespaces)
    return "\(headingLine)\n\(body)"
}

/// Splits a stored "Speaker: text" transcript into (speaker, text) lines.
func transcriptLines(_ transcript: String) -> [(speaker: String, text: String)] {
    transcript.split(separator: "\n").compactMap { raw in
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 24 {
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return ("", line)
    }
}

/// Parses the daemon's ISO start time ("2026-10-23T09:59:42").
func meetingDate(_ m: Meeting) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return m.startedAt.flatMap { f.date(from: $0) }
}

func durationText(_ sec: Int) -> String {
    if sec < 60 { return "\(sec)s" }
    let m = sec / 60
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m) min"
}

/// Human-friendly label for a T3 Code project path or ID.
func shortProjectName(_ raw: String?) -> String {
    let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == "~/.t3/scratch" || trimmed.hasSuffix("/.t3/scratch") {
        return "No project"
    }
    if trimmed.contains("/") {
        let name = (trimmed as NSString).lastPathComponent
        return name.isEmpty ? trimmed : name
    }
    return trimmed
}

/// Converts a hosted T3 Code thread URL into a native `t3code://` deep link when possible.
func t3AppURL(from urlString: String) -> URL? {
    if urlString.hasPrefix("t3code://") || urlString.hasPrefix("t3code-dev://") {
        return URL(string: urlString)
    }
    if let comps = URLComponents(string: urlString), comps.path.hasPrefix("/threads/") {
        let rest = String(comps.path.dropFirst("/threads/".count))
        if !rest.isEmpty {
            let query = comps.percentEncodedQuery.map { "?\($0)" } ?? ""
            if let deep = URL(string: "t3code://threads/\(rest)\(query)") {
                return deep
            }
        }
    }
    return URL(string: urlString)
}

/// Opens a native directory picker and returns the chosen path, if any.
@MainActor
func pickDirectoryPath(title: String, initialPath: String? = nil) -> String? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    if let initialPath, !initialPath.isEmpty {
        let expanded = (initialPath as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
}

/// Wrapping horizontal layout for metadata pills and sync badges so chips never crush vertically.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, x - spacing)
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, x > 0 ? x - spacing : 0)
        return CGSize(width: proposal.width ?? maxRowWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Modal sheet to create or edit a meeting folder and its optional T3 Code project mapping.
struct FolderEditorSheet: View {
    let heading: String
    let confirmLabel: String
    let t3Projects: [T3ProjectInfo]
    @State private var name: String
    @State private var t3Project: String
    let onCancel: () -> Void
    let onSave: (String, String?) -> Void
    @FocusState private var nameFocused: Bool

    init(
        heading: String,
        confirmLabel: String,
        t3Projects: [T3ProjectInfo] = [],
        initialName: String = "",
        initialProject: String = "",
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String?) -> Void
    ) {
        self.heading = heading
        self.confirmLabel = confirmLabel
        self.t3Projects = t3Projects
        _name = State(initialValue: initialName)
        _t3Project = State(initialValue: initialProject)
        self.onCancel = onCancel
        self.onSave = onSave
    }

    private var nonScratchProjects: [T3ProjectInfo] {
        t3Projects.filter { !$0.isScratch }
    }

    private var folderNamePlaceholder: String {
        let examples = nonScratchProjects.prefix(3).map(\.title)
        if !examples.isEmpty {
            return "e.g. \(examples.joined(separator: ", "))"
        }
        return "e.g. Work, Clients, Personal"
    }

    private var selectedProjectMenuLabel: String {
        let trimmed = t3Project.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Default project" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if let match = t3Projects.first(where: { $0.workspaceRoot == trimmed || $0.workspaceRoot == expanded || $0.id == trimmed }) {
            return match.title
        }
        return shortProjectName(trimmed)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading)
                .font(Theme.serifTitle(20))
                .foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: 6) {
                Text("Folder name")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
                TextField(folderNamePlaceholder, text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink)
                    .focused($nameFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    )
                    .onSubmit { if canSave { submit() } }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("T3 Code project (optional)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)

                if !t3Projects.isEmpty {
                    Menu {
                        Button("Default project") { t3Project = "" }
                        Divider()
                        ForEach(nonScratchProjects) { proj in
                            Button {
                                t3Project = proj.workspaceRoot
                                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    name = proj.title
                                }
                            } label: {
                                let label = "\(proj.title)  —  \(abbreviateHomePath(proj.workspaceRoot))"
                                if t3Project == proj.workspaceRoot {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                        if let scratch = t3Projects.first(where: { $0.isScratch }) {
                            Divider()
                            Button {
                                t3Project = scratch.workspaceRoot
                            } label: {
                                if t3Project == scratch.workspaceRoot {
                                    Label(scratch.title, systemImage: "checkmark")
                                } else {
                                    Text(scratch.title)
                                }
                            }
                        }
                        Divider()
                        Button("Choose Folder…") {
                            if let path = pickDirectoryPath(title: "Choose T3 Code Project Folder", initialPath: t3Project) {
                                t3Project = path
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.vermilion)
                            Text(selectedProjectMenuLabel)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.inkTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7.5)
                        .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }

                HStack(spacing: 8) {
                    TextField("Path to T3 Code project (or leave blank for default)", text: $t3Project)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Theme.elevatedMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                        )
                    Button("Choose…") {
                        if let path = pickDirectoryPath(title: "Choose T3 Code Project Folder", initialPath: t3Project) {
                            t3Project = path
                        }
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .fixedSize()
                }
                Text("Meetings in this folder open new T3 Code threads in this project.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary)
            }

            HStack {
                if !t3Project.isEmpty {
                    Button("Use Default") { t3Project = "" }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .buttonStyle(EditorialSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { submit() }
                    .buttonStyle(EditorialPrimaryButtonStyle())
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 460)
        .background(Theme.canvas)
        .onAppear { nameFocused = true }
    }

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let trimmedProject = t3Project.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(trimmedName, trimmedProject.isEmpty ? nil : trimmedProject)
    }
}

func abbreviateHomePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path.hasPrefix(home) {
        return "~" + String(path.dropFirst(home.count))
    }
    return path
}
