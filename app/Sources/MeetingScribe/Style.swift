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
        default: return String(target.prefix(1)).uppercased()
        }
    }

    private var label: String {
        switch target {
        case "notion": return "Synced to Notion"
        case "gdocs": return "Synced to Google Docs"
        case "gdrive": return "Saved to Google Drive"
        case "markdown": return "Saved as Markdown"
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
