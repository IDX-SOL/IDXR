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
            VStack(spacing: 2) {
                sidebarItem(.passwords, title: "Passwords", systemImage: "key.fill")
                sidebarItem(.notes, title: "Notes", systemImage: "note.text")
                sidebarItem(.tasks, title: "Tasks", systemImage: "checkmark.circle")
                if notes.hasLockedSection {
                    sidebarItem(.locked, title: "Locked Notes", systemImage: "lock.fill")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if updater.updateAvailable || updater.isInstalling {
                Button {
                    updater.checkForUpdates()
                } label: {
                    HStack(spacing: 7) {
                        if updater.isInstalling {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "icloud.and.arrow.down")
                        }
                        Text(updater.isInstalling ? "Updating…" : "Update")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 14)
                .disabled(!updater.canCheckForUpdates && !updater.isInstalling)
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
    }

    private func sidebarItem(_ item: AppSection, title: String, systemImage: String) -> some View {
        let selected = section == item
        return Button {
            selectSection(item)
        } label: {
            Label(title, systemImage: systemImage)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarTabButtonStyle())
    }

    private func selectSection(_ newValue: AppSection) {
        // Same-tab tap exits Trash (List selection never fires for an already-selected row).
        if newValue == section {
            if newValue == .notes, notes.showingDeleted {
                notes.showNotes()
            } else if newValue == .locked, notes.showingDeleted {
                notes.showLockedBin(false)
            }
            return
        }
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
}

private struct SidebarTabButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // No grey pressed/hover flash — selection highlight is enough.
        configuration.label
    }
}
