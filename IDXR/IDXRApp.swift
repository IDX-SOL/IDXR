import SwiftUI

enum AppSection: String, Identifiable, Hashable {
    case passwords
    case notes
    case tasks
    case locked

    var id: String { rawValue }

    var title: String {
        switch self {
        case .passwords: "Passwords"
        case .notes: "Notes"
        case .tasks: "Tasks"
        case .locked: "Locked Notes"
        }
    }
}

@main
struct IDXRApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .defaultSize(width: 980, height: 640)

        WindowGroup(id: "note", for: URL.self) { url in
            if let url = url.wrappedValue {
                NoteWindow(url: url)
            }
        }
        .defaultSize(width: 720, height: 560)
    }
}

struct RootView: View {
    @StateObject private var session = VaultSession()
    @StateObject private var notes = NotesStore.shared
    @StateObject private var updater = UpdaterService.shared
    @State private var section: AppSection = .notes
    @State private var admittingLocked = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if section == .passwords {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                } detail: {
                    PasswordsView()
                }
            } else if section == .tasks {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                } detail: {
                    TasksView()
                }
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                } content: {
                    NotesListColumn(store: notes)
                        .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
                } detail: {
                    NoteEditorColumn(store: notes)
                }
            }
        }
        .environmentObject(session)
        .frame(minWidth: 860, minHeight: 520)
        .onAppear {
            updater.checkInBackground()
        }
        .onChange(of: section) { _, newValue in
            switch newValue {
            case .notes:
                notes.showNotes()
                notes.revokeLockedEntry()
            case .tasks:
                notes.closeLocked()
                notes.revokeLockedEntry()
            case .locked:
                notes.showLocked()
            case .passwords:
                notes.closeLocked()
                notes.revokeLockedEntry()
            }
            if newValue != .passwords {
                session.lock()
            }
        }
        .onChange(of: notes.viewingLocked) { _, viewing in
            if viewing, section != .locked {
                section = .locked
            } else if !viewing, section == .locked {
                section = .notes
            }
        }
        .onChange(of: notes.hasLockedSection) { _, hasLocked in
            if !hasLocked, section == .locked {
                section = .notes
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                updater.checkInBackground()
            } else {
                notes.flushSave()
                TasksStore.shared.flush()
            }
        }
        .onDisappear {
            notes.flushSave()
            TasksStore.shared.flush()
            session.lock()
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: sectionSelection) {
                Label("Passwords", systemImage: "key.fill")
                    .tag(AppSection.passwords)
                Label("Notes", systemImage: "note.text")
                    .tag(AppSection.notes)
                Label("Tasks", systemImage: "checkmark.circle")
                    .tag(AppSection.tasks)
                if notes.hasLockedSection {
                    Label("Locked Notes", systemImage: "lock.fill")
                        .tag(AppSection.locked)
                }
            }
            .listStyle(.sidebar)

            if updater.updateAvailable || updater.isInstalling {
                Divider()
                Button {
                    updater.checkForUpdates()
                } label: {
                    HStack(spacing: 8) {
                        if updater.isInstalling {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.down.circle")
                        }
                        Text(updater.isInstalling ? "Updating…" : "Update")
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!updater.canCheckForUpdates && !updater.isInstalling)
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
    }

    private var sectionSelection: Binding<AppSection> {
        Binding(
            get: { section },
            set: { newValue in
                guard newValue != section else { return }
                if newValue == .locked {
                    guard !admittingLocked else { return }
                    admittingLocked = true
                    Task { @MainActor in
                        let entered = await notes.admitLockedSection()
                        admittingLocked = false
                        if entered {
                            section = .locked
                        }
                    }
                    return
                }
                section = newValue
            }
        )
    }
}
