// Dock app with a menu-bar badge. The Dock icon opens the main window; the
// menu-bar item shows recording status and quick actions.
import SwiftUI

@main
struct MeetingScribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(state)
        } label: {
            MenuBarLabel()
                .environmentObject(state)
                .onAppear { appDelegate.state = state }
        }

        Window("Meeting Scribe", id: "main") {
            MainWindow()
                .environmentObject(state)
                .onAppear { state.bootstrap() }
                .frame(minWidth: 840, minHeight: 480)
        }
        .defaultSize(width: 1020, height: 660)
        .commands { AppCommands(state: state) }

        Settings {
            SettingsView()
                .environmentObject(state)
        }
    }
}

/// Native macOS menus and global modifier shortcuts modeled after Slack and Linear.
struct AppCommands: Commands {
    @ObservedObject var state: AppState

    var body: some Commands {
        CommandMenu("Navigate") {
            Button("Quick Switcher & Commands…") {
                state.showShortcutsHelp = false
                state.showCommandPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("Search") {
                state.showCommandPalette = false
                state.focusSearchNonce += 1
            }
            .keyboardShortcut("f", modifiers: .command)

            Divider()

            Button("Previous Meeting") { state.selectAdjacentMeeting(delta: -1) }
                .keyboardShortcut(.upArrow, modifiers: .option)
            Button("Next Meeting") { state.selectAdjacentMeeting(delta: 1) }
                .keyboardShortcut(.downArrow, modifiers: .option)

            Divider()

            Button("Summary Tab") {
                if state.isSettingsKeyWindow {
                    state.activeSettingsTab = .destinations
                } else {
                    state.activeDetailTab = .summary
                }
            }
            .keyboardShortcut("1", modifiers: .command)
            Button("Transcript Tab") {
                if state.isSettingsKeyWindow {
                    state.activeSettingsTab = .health
                } else {
                    state.activeDetailTab = .transcript
                }
            }
            .keyboardShortcut("2", modifiers: .command)
            Button("My Notes Tab") {
                guard !state.isSettingsKeyWindow else { return }
                state.activeDetailTab = .notes
            }
            .keyboardShortcut("3", modifiers: .command)
            Button("Previous Tab") { state.selectAdjacentDetailTab(delta: -1) }
                .disabled(state.detail == nil)
            Button("Next Tab") { state.selectAdjacentDetailTab(delta: 1) }
                .disabled(state.detail == nil)

            Divider()

            Button("Keyboard Shortcuts") {
                state.showCommandPalette = false
                state.showShortcutsHelp.toggle()
            }
            .keyboardShortcut("/", modifiers: .command)
        }

        CommandMenu("Meeting") {
            Button("Copy Active View") { state.copyActiveTab() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(state.activeTabCopyPayload() == nil)

            Button("Copy Action Items") {
                state.copySection(matching: "action item", label: "Action Items")
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(state.detail?.summaryMd == nil)

            Button("Copy Key Decisions") {
                state.copySection(matching: "key decision", label: "Key Decisions")
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(state.detail?.summaryMd == nil)

            Divider()

            Button("Send to T3 Code") {
                if let m = state.detail { state.sendToT3Code(m) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!(state.detail?.canSendToT3 ?? false) || state.sendingToT3MeetingID != nil)

            Divider()

            Button("Edit Summary or Notes") { state.editTriggerNonce += 1 }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(state.detail == nil)

            Button("Rename Meeting…") { state.renameTriggerNonce += 1 }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(state.detail == nil)
        }

        CommandMenu("Recording") {
            if state.isRecording {
                Button("Stop Recording") { state.stopRecording() }
                    .keyboardShortcut("r")
                    .disabled(state.stopping)
            } else {
                Button("Start Recording") {
                    state.selectedMeetingID = nil
                    state.startRecording()
                }
                .keyboardShortcut("r")
                .disabled(!state.daemonUp)
            }
        }
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Rendered by AppKit in the status bar; keep it tiny.
        Group {
            if state.isRecording {
                HStack(spacing: 3) {
                    Image(systemName: "record.circle.fill")
                    Text(state.elapsedString).monospacedDigit()
                }
            } else if state.isProcessing {
                Image(systemName: "waveform.circle")
            } else {
                Image(systemName: "mic")
            }
        }
        // The label lives for the whole app, so it owns the shared open-window action.
        .onAppear {
            state.openMainWindow = {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
