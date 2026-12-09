import AppKit
import SwiftUI

@MainActor
private final class PasswordChrome: ObservableObject {
    @Published var textScale: CGFloat = 1
    @Published var selectedGroupID: UUID?
    var draggedItemID: UUID?
    var draggedGroupID: UUID?
    var lastDrop: String?
    var dragSteps = 0
    var dragStride: CGFloat = 0
    var rowHits: [PasswordHit] = []
    var blocked = false
    var monitors: [Any] = []

    func zoom(by factor: CGFloat) {
        let next = min(1.8, max(0.85, textScale * factor))
        if abs(next - textScale) > 0.004 {
            textScale = next
        }
    }

    var modifiedColumnWidth: CGFloat { 208 * textScale }
    var actionColumnWidth: CGFloat { 52 * textScale }
}

private struct PasswordDraft: Identifiable {
    let id = UUID()
    var itemID: UUID?
    var label: String
    var username: String
    var password: String
    var groupName: String

    static func makeNew(groupName: String = "") -> PasswordDraft {
        PasswordDraft(itemID: nil, label: "", username: "", password: "", groupName: groupName)
    }

    static func edit(_ item: PasswordItem, groupName: String) -> PasswordDraft {
        PasswordDraft(itemID: item.id, label: item.label, username: item.username, password: item.password, groupName: groupName)
    }
}

struct PasswordsView: View {
    @EnvironmentObject private var session: VaultSession
    @StateObject private var chrome = PasswordChrome()
    @State private var query = ""
    @State private var prompted = false
    @State private var editor: PasswordDraft?
    @State private var showAddGroup = false
    @State private var newGroupName = ""
    @State private var renameTarget: PasswordGroup?
    @State private var renameText = ""
    @State private var groupError: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        Group {
            if session.phase == .unlocked {
                unlocked
            } else {
                locked
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .defaultScrollAnchor(.top)
        .navigationTitle("Passwords")
        .onAppear {
            guard !prompted else { return }
            prompted = true
            session.unlock()
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .unlocked {
                searchFocused = true
            }
        }
        .sheet(item: $editor) { draft in
            PasswordEditor(draft: draft, groups: namedGroupNames) { id, label, username, password, groupName in
                session.savePassword(id: id, label: label, username: username, password: password, groupName: groupName)
            } onDelete: { id in
                session.deleteItem(id)
            }
        }
    }

    private var locked: some View {
        VStack(spacing: 16) {
            Image(systemName: "touchid")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Unlock Passwords")
                .font(.title2.weight(.semibold))
            Text("IDXR asks for Touch ID. If this Mac has no fingerprint set up, it asks for your Mac password.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 440)
            if session.phase == .unlocking {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for Touch ID or your Mac password…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                if case .failed(let message) = session.phase {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                Button(unlockButtonTitle) {
                    session.unlock()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var unlocked: some View {
        VStack(alignment: .leading, spacing: 0) {
            controlBar
            Divider()
            if let lastError = session.lastError {
                Text(lastError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
            if displayGroups.isEmpty && trimmedQuery.isEmpty {
                emptyState
            } else if !trimmedQuery.isEmpty && matches.isEmpty {
                ContentUnavailableView(
                    "No matches",
                    systemImage: "magnifyingglass",
                    description: Text("Nothing is close to “\(trimmedQuery)”.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .defaultScrollAnchor(.top)
        .onAppear { installInputMonitors() }
        .onDisappear { removeInputMonitors() }
        .onChange(of: inputBlocked) { _, blocked in
            chrome.blocked = blocked
        }
        .alert("Add Group", isPresented: $showAddGroup) {
            TextField("Group name", text: $newGroupName)
            Button("Cancel", role: .cancel) { newGroupName = "" }
            Button("Add") { commitAddGroup() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Passwords in this category are listed under the group name.")
        }
        .alert("Rename Group", isPresented: renamePresented) {
            TextField("Group name", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Save") { commitRename() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("The passwords stay in this group.")
        }
        .alert("Group", isPresented: errorPresented) {
            Button("OK", role: .cancel) { groupError = nil }
        } message: {
            Text(groupError ?? "")
        }
    }

    private var controlBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                searchField
                countText
                addButtons
            }
            .frame(minWidth: 640)

            VStack(alignment: .leading, spacing: 8) {
                searchField
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        countText
                        Spacer(minLength: 8)
                        addButtons
                    }
                    .frame(minWidth: 420)

                    VStack(alignment: .leading, spacing: 8) {
                        countText
                        addButtons
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search labels, usernames, or groups", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .frame(maxWidth: .infinity)
    }

    private var countText: some View {
        Text(countLabel)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var addButtons: some View {
        HStack(spacing: 8) {
            Button(action: exportPasswords) {
                Label("Export CSV", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
            .help("Export CSV")
            .accessibilityLabel("Export CSV")
            .disabled(session.vault.passwordCount == 0)

            Button {
                showAddGroup = true
            } label: {
                Label("Add Group", systemImage: "folder.badge.plus")
            }
            .fixedSize()

            Button {
                editor = .makeNew()
            } label: {
                Label("Add Password", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            columnHeader
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if trimmedQuery.isEmpty {
                        ForEach(listRows) { row in
                            dragRow(row, columns: true)
                        }
                        .animation(.spring(response: 0.38, dampingFraction: 0.9), value: listRows.map(\.id))
                    } else {
                        ForEach(matches) { match in
                            if !match.groupName.isEmpty {
                                Text(match.groupName)
                                    .font(.system(size: 13 * chrome.textScale, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                            }
                            passwordRow(match.item, groupName: match.groupName, columns: true)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .coordinateSpace(name: "passwordList")
                .onPreferenceChange(PasswordHitKey.self) { chrome.rowHits = $0 }
            }
            .defaultScrollAnchor(.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func dragRow(_ row: PasswordTableRow, columns: Bool) -> some View {
        if row.kind == .group, let group = session.vault.groups.first(where: { $0.id == row.groupID }) {
            VStack(alignment: .leading, spacing: 2) {
                groupTitleRow(group)
                if group.items.isEmpty {
                    Text("No passwords in this group")
                        .font(.system(size: 13 * chrome.textScale))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
            .passwordHit(id: row.id, isGroup: true, groupID: row.groupID, itemID: nil)
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("passwordList"))
                    .onChanged { value in
                        followGroupDrag(group.id, at: value.location.y, from: value.startLocation.y)
                    }
                    .onEnded { _ in
                        endListDrag()
                    }
            )
            if endsNamedGroup(row) {
                groupSeparator
            }
        } else if let itemID = row.itemID, let item = item(id: itemID, in: row.groupID) {
            passwordRow(item, groupName: groupName(for: row.groupID), columns: columns)
                .contentShape(Rectangle())
                .passwordHit(id: row.id, isGroup: false, groupID: row.groupID, itemID: itemID)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("passwordList"))
                        .onChanged { value in
                            followDrag(item.id, at: value.location.y, from: value.startLocation.y)
                        }
                        .onEnded { _ in
                            endListDrag()
                        }
                )
            if endsNamedGroup(row) {
                groupSeparator
            }
        }
    }

    private func endListDrag() {
        session.endDragUndo(moved: chrome.dragSteps != 0)
        chrome.draggedItemID = nil
        chrome.draggedGroupID = nil
        chrome.lastDrop = nil
        chrome.dragSteps = 0
        chrome.dragStride = 0
    }

    private func followDrag(_ itemID: UUID, at y: CGFloat, from start: CGFloat) {
        guard chrome.draggedGroupID == nil else { return }
        chrome.draggedItemID = itemID
        if chrome.dragStride == 0 {
            let height = chrome.rowHits.first { $0.itemID == itemID }?.height ?? (28 * chrome.textScale)
            chrome.dragStride = max(height, 16)
        }
        let rows = listRows
        guard let current = rows.firstIndex(where: { $0.itemID == itemID }) else { return }
        let distance = y - start
        let lead = min(6, chrome.dragStride * 0.22)
        guard abs(distance) >= lead else { return }
        let steps = 1 + Int((abs(distance) - lead) / chrome.dragStride)
        let wanted = distance < 0 ? -steps : steps
        guard wanted != chrome.dragSteps else { return }
        let movingDown = wanted > chrome.dragSteps
        if chrome.dragSteps == 0 {
            session.beginDragUndo()
        }
        let moved: Bool
        if movingDown, current + 1 < rows.count {
            moved = applyRow(rows[current + 1], movingDown: true, dragging: itemID)
        } else if !movingDown, current > 0 {
            moved = applyRow(rows[current - 1], movingDown: false, dragging: itemID)
        } else {
            moved = false
        }
        if moved {
            chrome.dragSteps += movingDown ? 1 : -1
        }
    }

    private func followGroupDrag(_ groupID: UUID, at y: CGFloat, from start: CGFloat) {
        guard chrome.draggedItemID == nil else { return }
        chrome.draggedGroupID = groupID
        if chrome.dragStride == 0 {
            chrome.dragStride = max(groupBlockHeight(groupID), 28 * chrome.textScale)
        }
        guard session.vault.groups.contains(where: { $0.id == groupID }) else { return }
        let distance = y - start
        let lead = min(10, chrome.dragStride * 0.18)
        guard abs(distance) >= lead else { return }
        let steps = 1 + Int((abs(distance) - lead) / chrome.dragStride)
        let wanted = distance < 0 ? -steps : steps
        guard wanted != chrome.dragSteps else { return }
        let movingDown = wanted > chrome.dragSteps
        if chrome.dragSteps == 0 {
            session.beginDragUndo()
        }
        if dropGroup(groupID, down: movingDown) {
            chrome.dragSteps += movingDown ? 1 : -1
        }
    }

    private func groupBlockHeight(_ groupID: UUID) -> CGFloat {
        let hits = chrome.rowHits.filter { $0.groupID == groupID }
        guard let minY = hits.map(\.minY).min(), let maxY = hits.map(\.maxY).max() else {
            return 36 * chrome.textScale
        }
        return max(maxY - minY, 28 * chrome.textScale)
    }

    @discardableResult
    private func dropGroup(_ groupID: UUID, down: Bool) -> Bool {
        guard let index = session.vault.groups.firstIndex(where: { $0.id == groupID }) else { return false }
        let target = down ? index + 1 : index - 1
        guard session.vault.groups.indices.contains(target) else { return false }
        let neighbor = session.vault.groups[target].id
        let slot = "group|\(groupID)|\(neighbor)|\(down)"
        guard chrome.lastDrop != slot else { return false }
        chrome.lastDrop = slot
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            session.moveGroup(groupID, down: down)
        }
        return true
    }

    @discardableResult
    private func applyRow(_ row: PasswordTableRow, movingDown: Bool, dragging itemID: UUID) -> Bool {
        if row.kind == .group {
            if !movingDown && isFirstItem(itemID, in: row.groupID) {
                return moveAboveGroup(row.groupID, itemID: itemID)
            }
            return dropPassword(anchor: nil, in: row.groupID, placeAfter: false)
        }
        guard let anchor = row.itemID else { return false }
        return dropPassword(anchor: anchor, in: row.groupID, placeAfter: movingDown)
    }

    private func isFirstItem(_ itemID: UUID, in groupID: UUID) -> Bool {
        session.vault.groups.first { $0.id == groupID }?.items.first?.id == itemID
    }

    /// The line directly above this group name.
    private func moveAboveGroup(_ groupID: UUID, itemID: UUID) -> Bool {
        let rows = listRows
        guard let header = rows.firstIndex(where: { $0.kind == .group && $0.groupID == groupID }), header > 0 else { return false }
        let previous = rows[header - 1]
        if previous.kind == .group {
            return dropPassword(anchor: nil, in: previous.groupID, placeAfter: false)
        }
        guard let anchor = previous.itemID else { return false }
        return dropPassword(anchor: anchor, in: previous.groupID, placeAfter: true)
    }

    @discardableResult
    private func dropPassword(anchor: UUID?, in groupID: UUID, placeAfter: Bool) -> Bool {
        guard let dragged = chrome.draggedItemID, dragged != anchor else { return false }
        let slot = "\(groupID)|\(anchor?.uuidString ?? "top")|\(placeAfter)"
        guard chrome.lastDrop != slot else { return false }
        chrome.lastDrop = slot
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            session.movePassword(dragged, toGroup: groupID, anchor: anchor, placeAfter: placeAfter)
        }
        return true
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No passwords yet", systemImage: "key")
        } description: {
            Text("Add a password and put it in a group, such as Work or Personal.")
        } actions: {
            Button("Add Password") {
                editor = .makeNew()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct PasswordTableRow: Identifiable, Equatable {
        enum Kind: Equatable { case group, item }
        var id: String
        var kind: Kind
        var groupID: UUID
        var itemID: UUID?
    }

    private var listRows: [PasswordTableRow] {
        var rows: [PasswordTableRow] = []
        for group in displayGroups {
            let named = !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if named {
                rows.append(PasswordTableRow(id: "g-\(group.id.uuidString)", kind: .group, groupID: group.id))
            }
            for item in group.items {
                rows.append(PasswordTableRow(id: "i-\(item.id.uuidString)", kind: .item, groupID: group.id, itemID: item.id))
            }
        }
        return rows
    }

    private func endsNamedGroup(_ row: PasswordTableRow) -> Bool {
        guard let group = session.vault.groups.first(where: { $0.id == row.groupID }) else { return false }
        guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if row.kind == .group { return group.items.isEmpty }
        return group.items.last?.id == row.itemID
    }

    private var groupSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(height: 1)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    private func item(id: UUID, in groupID: UUID) -> PasswordItem? {
        session.vault.groups.first { $0.id == groupID }?.items.first { $0.id == id }
    }

    private func groupName(for id: UUID) -> String {
        session.vault.groups.first { $0.id == id }?.name ?? ""
    }

    private func groupTitleRow(_ group: PasswordGroup) -> some View {
        Text(group.name)
            .font(.system(size: 13 * chrome.textScale, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                beginRename(group.id, name: group.name)
            }
            .onTapGesture {
                chrome.selectedGroupID = group.id
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            .help("Double-click to rename. Press Delete to clear the group name. Drag the group name to move the group and its passwords. Drag a password under this name to add it to the group.")
    }

    private func passwordRow(_ item: PasswordItem, groupName: String, columns: Bool) -> some View {
        PasswordRow(item: item, columns: columns, scale: chrome.textScale) {
            editor = .edit(item, groupName: groupName)
        } onDelete: {
            session.deleteItem(item.id)
        }
    }

    private func beginRename(_ id: UUID, name: String) {
        guard let group = session.vault.groups.first(where: { $0.id == id }) else { return }
        chrome.selectedGroupID = id
        renameTarget = group
        renameText = name
    }

    private var columnHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Label")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Username")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Password")
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear
                .frame(width: chrome.modifiedColumnWidth)
            Color.clear
                .frame(width: chrome.actionColumnWidth)
        }
        .font(.system(size: 11 * chrome.textScale))
        .foregroundStyle(.secondary)
        .padding(.bottom, 16 * chrome.textScale)
    }

    private var displayGroups: [PasswordGroup] {
        session.vault.groups
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matches: [PasswordMatch] {
        PasswordSearch.rank(query: query, groups: session.vault.groups)
    }

    private var unlockButtonTitle: String {
        if case .failed = session.phase { return "Try Again" }
        return "Unlock"
    }

    private var countLabel: String {
        if !trimmedQuery.isEmpty {
            let count = matches.count
            return count == 1 ? "1 match" : "\(count) matches"
        }
        let count = session.vault.passwordCount
        return count == 1 ? "1 password" : "\(count) passwords"
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { groupError != nil }, set: { if !$0 { groupError = nil } })
    }

    private func commitAddGroup() {
        if let message = session.addGroup(named: newGroupName) {
            groupError = message
        }
        newGroupName = ""
    }

    private func commitRename() {
        guard let renameTarget else { return }
        if let message = session.renameGroup(renameTarget.id, to: renameText) {
            groupError = message
        }
        self.renameTarget = nil
    }

    private func exportPasswords() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "IDXR Passwords.csv"
        panel.prompt = "Export"
        panel.title = "Export CSV"
        let format = NSTextField(labelWithString: "Format: CSV")
        format.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        panel.accessoryView = format
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try csvExport().write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            groupError = "Unable to export"
        }
    }

    private func csvExport() -> String {
        var lines = ["Group,Label,Username,Password,Modified"]
        for group in displayGroups {
            for item in group.items {
                let changed = item.updatedAt.idxrStamp
                let fields = [group.name, item.label, item.username, item.password, changed].map(csvField)
                lines.append(fields.joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private var namedGroupNames: [String] {
        displayGroups.map(\.name).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var columnMinWidth: CGFloat {
        560 * chrome.textScale
    }

    private var inputBlocked: Bool {
        editor != nil || showAddGroup || renameTarget != nil
    }

    private func installInputMonitors() {
        guard chrome.monitors.isEmpty else { return }
        let chrome = chrome
        let session = session
        let zoom = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { event in
            guard !chrome.blocked, event.window === NSApp.keyWindow else { return event }
            if event.type == .magnify {
                chrome.zoom(by: 1 + event.magnification)
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let zoomScroll = flags.contains(.command) || flags.contains(.control) || !event.hasPreciseScrollingDeltas
            guard zoomScroll else { return event }
            let delta = event.scrollingDeltaY
            guard abs(delta) > 0.01 else { return event }
            let lines = event.hasPreciseScrollingDeltas ? delta : (abs(delta) > 3 ? delta / 10 : delta)
            let step: CGFloat = event.hasPreciseScrollingDeltas ? 0.0035 : 0.05
            chrome.zoom(by: 1 + lines * step)
            return nil
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !chrome.blocked else { return event }
            guard let window = event.window, window === NSApp.keyWindow || window === NSApp.mainWindow else { return event }
            guard window.attachedSheet == nil, window.sheets.isEmpty else { return event }
            let typing = event.window?.firstResponder is NSTextView || event.window?.firstResponder is NSTextField
            let stepped = (flags.contains(.command) || flags.contains(.control)) && flags.isDisjoint(with: [.option, .shift])
            let textUndo = event.window?.firstResponder?.undoManager
            if stepped, typing, event.keyCode == 6, textUndo?.canUndo == true {
                return event
            }
            if stepped, typing, event.keyCode == 16, textUndo?.canRedo == true {
                textUndo?.redo()
                return nil
            }
            if stepped, event.keyCode == 6 {
                session.undo()
                return nil
            }
            if stepped, event.keyCode == 16 {
                session.redo()
                return nil
            }
            let delete = event.keyCode == 51 || event.keyCode == 117
            guard delete, flags.isEmpty else { return event }
            if typing { return event }
            guard let id = chrome.selectedGroupID else { return event }
            session.releaseGroup(id)
            chrome.selectedGroupID = nil
            return nil
        }
        chrome.monitors = [zoom, keys].compactMap { $0 }
    }

    private func removeInputMonitors() {
        for monitor in chrome.monitors {
            NSEvent.removeMonitor(monitor)
        }
        chrome.monitors.removeAll()
    }

    private func csvField(_ value: String) -> String {
        guard value.contains(where: { ",\"\n\r".contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

private struct PasswordHit: Equatable {
    var id: String
    var isGroup: Bool
    var groupID: UUID
    var itemID: UUID?
    var minY: CGFloat
    var maxY: CGFloat

    var midY: CGFloat { (minY + maxY) / 2 }
    var height: CGFloat { max(maxY - minY, 1) }
}

private struct PasswordHitKey: PreferenceKey {
    static var defaultValue: [PasswordHit] = []
    static func reduce(value: inout [PasswordHit], nextValue: () -> [PasswordHit]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func passwordHit(id: String, isGroup: Bool, groupID: UUID, itemID: UUID?) -> some View {
        background {
            GeometryReader { geo in
                let frame = geo.frame(in: .named("passwordList"))
                Color.clear.preference(
                    key: PasswordHitKey.self,
                    value: [PasswordHit(id: id, isGroup: isGroup, groupID: groupID, itemID: itemID, minY: frame.minY, maxY: frame.maxY)]
                )
            }
        }
    }
}

private struct PasswordRow: View {
    var item: PasswordItem
    var columns: Bool
    var scale: CGFloat
    var modifiedWidth: CGFloat = 208
    var actionWidth: CGFloat = 52
    var onEdit: () -> Void
    var onDelete: () -> Void
    @State private var copied: CopiedField?
    @State private var confirmDelete = false
    /// Compact until pressed; then fields can grow and push the next row down.
    @State private var expanded = false

    private enum CopiedField {
        case username
        case password
    }

    private var fieldLines: Int { expanded ? 12 : 1 }

    var body: some View {
        Group {
            if columns {
                wide
            } else {
                compact
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                expanded.toggle()
            }
        }
        .contextMenu {
            Button("Edit", action: onEdit)
            Button("Copy Username") { copy(item.username, field: .username) }
                .disabled(item.username.isEmpty)
            Button("Copy Password") { copy(item.password, field: .password) }
                .disabled(item.password.isEmpty)
            Divider()
            Button("Delete") { confirmDelete = true }
        }
        .confirmationDialog("Delete this password?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Password", action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will be removed from this Mac.")
        }
    }

    private var wide: some View {
        HStack(alignment: .top, spacing: 12) {
            wrapping(Text(item.label).font(.system(size: 13 * scale, weight: .semibold)))
                .frame(maxWidth: .infinity, alignment: .leading)

            valueWithCopy(item.username, empty: "—", monospaced: false, field: .username, lines: fieldLines)
                .frame(maxWidth: .infinity, alignment: .leading)

            valueWithCopy(item.password, empty: "—", monospaced: true, field: .password, lines: fieldLines)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(modifiedText)
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: modifiedWidth * scale, alignment: .leading)

            actionButtons
                .frame(width: actionWidth * scale, alignment: .trailing)
        }
        .padding(.vertical, expanded ? 6 : 3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.black.opacity(0.001))
        .contentShape(Rectangle())
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .top, spacing: 8) {
                wrapping(Text(item.label).font(.system(size: 13 * scale, weight: .semibold)))
                Spacer(minLength: 8)
                Text(modifiedText)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            valueWithCopy(item.username, empty: "", monospaced: false, field: .username, lines: fieldLines)
            valueWithCopy(item.password, empty: "—", monospaced: true, field: .password, lines: fieldLines)
            actionButtons
        }
        .padding(.vertical, expanded ? 6 : 3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 12 * scale))
            }
            .buttonStyle(.borderless)
            .help("Edit")
            .accessibilityLabel("Edit")

            Button {
                confirmDelete = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12 * scale))
            }
            .buttonStyle(.borderless)
            .help("Delete")
            .accessibilityLabel("Delete")
        }
        .fixedSize()
    }

    @ViewBuilder
    private func valueWithCopy(_ value: String, empty: String, monospaced: Bool, field: CopiedField, lines: Int = 3) -> some View {
        let shown = value.isEmpty ? empty : value
        if !shown.isEmpty || !value.isEmpty {
            HStack(alignment: .top, spacing: 4) {
                if !shown.isEmpty {
                    Text(shown)
                        .font(.system(size: 13 * scale, design: monospaced ? .monospaced : .default))
                        .foregroundStyle(value.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(lines)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: fieldMinHeight(shown, limit: lines), alignment: .topLeading)
                        .textSelection(.enabled)
                }
                if !value.isEmpty {
                    Button {
                        copy(value, field: field)
                    } label: {
                        Image(systemName: copied == field ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9 * scale))
                            .foregroundStyle(copied == field ? Color.green : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(field == .username ? "Copy Username" : "Copy Password")
                    .accessibilityLabel(field == .username ? "Copy Username" : "Copy Password")
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Keeps row height in sync with multi-line values (textSelection can undersize layout).
    private func fieldMinHeight(_ value: String, limit: Int) -> CGFloat {
        guard limit > 1 else { return 16 * scale }
        let newlines = value.split(separator: "\n", omittingEmptySubsequences: false).count
        let count = min(max(newlines, 1), limit)
        return CGFloat(count) * 16 * scale
    }

    private var changedText: String {
        item.updatedAt.idxrStamp
    }

    private var modifiedText: String {
        "Modified \(changedText)"
    }

    private func wrapping(_ text: Text) -> some View {
        text
            .lineLimit(fieldLines)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func copy(_ value: String, field: CopiedField) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copied = field
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if copied == field { copied = nil }
        }
    }
}

private struct PasswordEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var username: String
    @State private var password: String
    @State private var groupName: String
    @State private var confirmDelete = false

    private let itemID: UUID?
    private let groups: [String]
    var onSave: (UUID?, String, String, String, String) -> Void
    var onDelete: (UUID) -> Void

    init(
        draft: PasswordDraft,
        groups: [String],
        onSave: @escaping (UUID?, String, String, String, String) -> Void,
        onDelete: @escaping (UUID) -> Void
    ) {
        itemID = draft.itemID
        self.groups = groups
        _label = State(initialValue: draft.label)
        _username = State(initialValue: draft.username)
        _password = State(initialValue: draft.password)
        _groupName = State(initialValue: draft.groupName)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var groupControl: some View {
        HStack(spacing: 0) {
            TextField("New group name", text: $groupName)
                .textFieldStyle(.plain)
                .padding(.leading, 8)
            if !groups.isEmpty {
                Menu {
                    ForEach(groups, id: \.self) { name in
                        Button {
                            groupName = name
                        } label: {
                            if groupName == name {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Groups")
                .accessibilityLabel("Groups")
            }
        }
        .padding(.trailing, groups.isEmpty ? 0 : 4)
        .padding(.vertical, 3)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(itemID == nil ? "New Password" : "Edit Password")
                .font(.title3.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Label")
                    TextField("Bank, email, server", text: $label)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Username")
                    TextField("Username", text: $username)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Password")
                    TextField("Password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Group")
                    groupControl
                }
            }

            HStack {
                if itemID != nil {
                    Button("Delete") {
                        confirmDelete = true
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .confirmationDialog("Delete this password?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Password") {
                if let itemID {
                    onDelete(itemID)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will be removed from this Mac.")
        }
    }

    private func save() {
        onSave(itemID, label, username, password, groupName)
        dismiss()
    }
}
