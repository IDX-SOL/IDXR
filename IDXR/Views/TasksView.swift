import AppKit
import SwiftUI

struct TaskItem: Identifiable {
    var id: URL { url }
    var url: URL
    var customTitle: String?
    var modified: Date
    var done: Bool
    var isCSV: Bool
    var tint: TaskTint?
    var text: NSAttributedString

    var title: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        return TaskText.heading(text)
    }
}

enum TaskTint: String, CaseIterable, Identifiable {
    case yellow, green, pink, blue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .pink: "Pink"
        case .blue: "Blue"
        }
    }

    var keyword: String { "idxr-task-tint-\(rawValue)" }

    var swatch: Color {
        switch self {
        case .yellow: Color(nsColor: NoteHighlight.yellow)
        case .green: Color(nsColor: NoteHighlight.green)
        case .pink: Color(nsColor: NoteHighlight.pink)
        case .blue: Color(nsColor: NoteHighlight.blue)
        }
    }

    var fill: Color { swatch.opacity(0.42) }

    static func matching(_ keywords: [String]) -> TaskTint? {
        allCases.first { keywords.contains($0.keyword) }
    }
}

enum TaskEditTarget {
    case name
    case details
}

private enum TaskClickZone {
    case head
    case details
}

@MainActor
final class TasksStore: ObservableObject {
    static let shared = TasksStore()

    @Published private(set) var open: [TaskItem] = []
    @Published private(set) var done: [TaskItem] = []
    @Published var expandedURL: URL?
    @Published var editingURL: URL?
    @Published var editTarget: TaskEditTarget = .name
    @Published var detailFocus = 0
    @Published var selection: Set<URL> = []
    @Published var draftTitle = ""
    @Published var draftText = NSAttributedString(string: "")

    let bridge = EditorBridge()
    private var order = TaskOrder()
    private var lastTitle = ""
    private var lastText = NSAttributedString(string: "")
    private var saveTask: Task<Void, Never>?
    private var pendingEdit: PendingEdit?
    private var selectionAnchor: URL?
    private var undoStack: [TaskStep] = []
    private var redoStack: [TaskStep] = []
    private var pendingUndo: TaskStep?
    private var editUndoOpen = false
    private var editChanged = false
    private var applyingUndo = false
    private var reorderUndo = false
    private var directory: URL { AppPaths.tasksDirectory }
    private var orderURL: URL { directory.appendingPathComponent("order.json") }

    private init() {
        reload()
    }

    func add(named raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        flush()
        prepareUndo()
        let url = uniqueURL(base: name)
        do {
            try write(NSAttributedString(string: ""), to: url, title: name, done: false, csv: false, tint: nil, preserveDate: nil)
            order.open.insert(url.lastPathComponent, at: 0)
            persistOrder()
            reload()
            finishUndoStep()
        } catch {
            cancelUndoStep()
        }
    }

    func adopt(_ url: URL) {
        guard let snapshot = NotesStore.shared.snapshotForTask(url) else { return }
        flush()
        NotesStore.shared.prepareExternalUndo()
        prepareUndo()
        pendingUndo?.noteToRestore = TaskNoteFile(url: url, data: snapshot.data, modified: snapshot.modified)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = uniqueURL(base: snapshot.baseName)
            try snapshot.data.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([
                .posixPermissions: 0o600,
                .modificationDate: snapshot.modified,
            ], ofItemAtPath: destination.path)
            NotesStore.shared.markExternalTask(destination.lastPathComponent)
            NotesStore.shared.removeMovedNote(url)
            order.open.insert(destination.lastPathComponent, at: 0)
            persistOrder()
            reload()
            finishUndoStep()
            NotesStore.shared.finishExternalUndo()
        } catch {
            cancelUndoStep()
            NotesStore.shared.cancelExternalUndo()
        }
    }

    func removeTaskFile(named name: String) {
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        open.removeAll { $0.url.lastPathComponent == name }
        done.removeAll { $0.url.lastPathComponent == name }
        captureOrderFromItems()
    }

    func restoreTaskFile(named name: String, data: Data, modified: Date) {
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([
            .posixPermissions: 0o600,
            .modificationDate: modified,
        ], ofItemAtPath: url.path)
        if !order.open.contains(name), !order.done.contains(name) {
            order.open.insert(name, at: 0)
            persistOrder()
        }
        reload()
    }

    func deleteTask(_ url: URL) {
        delete(url)
    }

    func moveToNote(_ url: URL) {
        if editingURL == url { flush() }
        guard let item = item(url) else { return }
        prepareUndo()
        guard let note = NotesStore.shared.receiveFromTask(
            text: item.text,
            title: item.customTitle,
            csv: item.isCSV,
            modified: item.modified
        ) else {
            cancelUndoStep()
            return
        }
        pendingUndo?.noteToRemove = note
        delete(url, recordUndo: false)
        finishUndoStep()
    }

    func toggleDone(_ url: URL) {
        if editingURL == url { flush() }
        guard let item = item(url) else { return }
        prepareUndo()
        do {
            try write(item.text, to: item.url, title: item.customTitle, done: !item.done, csv: item.isCSV, tint: nil, preserveDate: item.modified)
        } catch {
            cancelUndoStep()
            return
        }
        var moved = item
        moved.done.toggle()
        moved.tint = nil
        open.removeAll { $0.url == url }
        done.removeAll { $0.url == url }
        if moved.done {
            done.insert(moved, at: 0)
        } else {
            open.insert(moved, at: 0)
        }
        captureOrderFromItems()
        finishUndoStep()
    }

    @discardableResult
    func shift(_ url: URL, down: Bool) -> Bool {
        var moved = false
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            moved = shiftList(&open, url, down: down) || shiftList(&done, url, down: down)
        }
        if moved {
            captureOrderFromItems()
        }
        return moved
    }

    func expand(_ url: URL) {
        selectOnly(url)
        // Same-task clicks stay open; only another task (or Done) closes the editor.
        if expandedURL == url || editingURL == url {
            return
        }
        expandedURL = url
    }

    func closeDetails() {
        requestCollapse()
    }

    func clearPage() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if expandedURL != nil || editingURL != nil {
            requestCollapse()
        }
        selection = []
        selectionAnchor = nil
    }

    func requestCollapse() {
        guard expandedURL != nil || editingURL != nil else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        finishCollapse()
    }

    func finishCollapse() {
        saveTask?.cancel()
        saveTask = nil
        if editingURL != nil {
            pendingEdit = PendingEdit(
                url: editingURL!,
                title: draftTitle,
                text: draftText,
                priorTitle: lastTitle,
                priorText: lastText
            )
        }
        editingURL = nil
        expandedURL = nil
        Task { @MainActor in
            self.commitPending()
        }
    }

    func edit(_ url: URL, target: TaskEditTarget) {
        if editingURL == url {
            focusEdit(target)
            return
        }
        editTarget = target
        if target == .details {
            detailFocus += 1
        }
        beginEdit(url)
    }

    /// Switch subject ↔ details on the task already being edited without collapsing.
    func focusEdit(_ target: TaskEditTarget) {
        guard editingURL != nil, editTarget != target else { return }
        editTarget = target
        if target == .details {
            detailFocus += 1
        }
    }

    func textChanged(_ value: NSAttributedString) {
        draftText = value
        scheduleSave()
    }

    func titleChanged() {
        scheduleSave()
    }

    func deleteSelected() {
        let targets = selection
        guard !targets.isEmpty else { return }
        prepareUndo()
        for url in targets {
            delete(url, recordUndo: false)
        }
        finishUndoStep()
    }

    func deleteFromMenu(_ url: URL) {
        if !selection.contains(url) {
            selectOnly(url)
        }
        deleteSelected()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        commitPending()
        saveEditing()
        sealEditUndo()
    }

    private func beginEdit(_ url: URL) {
        flush()
        guard let item = item(url) else { return }
        prepareUndo()
        editUndoOpen = true
        selectOnly(url)
        expandedURL = url
        editingURL = url
        lastTitle = item.title
        lastText = item.text
        draftTitle = item.title
        draftText = item.text
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            saveEditing()
        }
    }

    private func saveEditing() {
        guard let url = editingURL else { return }
        commit(url: url, title: draftTitle, text: draftText, priorTitle: lastTitle, priorText: lastText)
    }

    private func commitPending() {
        guard let pending = pendingEdit else { return }
        pendingEdit = nil
        commit(url: pending.url, title: pending.title, text: pending.text, priorTitle: pending.priorTitle, priorText: pending.priorText)
    }

    private func commit(url: URL, title: String, text: NSAttributedString, priorTitle: String, priorText: NSAttributedString) {
        guard let current = item(url) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Untitled" : trimmed
        let titleChanged = name != priorTitle
        let textChanged = !text.isEqual(to: priorText)
        guard titleChanged || textChanged else { return }
        editChanged = true
        do {
            try write(text, to: url, title: name, done: current.done, csv: current.isCSV, tint: current.done ? nil : current.tint, preserveDate: nil)
        } catch {
            return
        }
        lastTitle = name
        lastText = text
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        update(url) { item in
            item.customTitle = name
            item.text = text
            item.modified = modified
        }
    }

    private func delete(_ url: URL, recordUndo: Bool = true) {
        if recordUndo { prepareUndo() }
        saveTask?.cancel()
        saveTask = nil
        if editingURL == url { editingURL = nil }
        if expandedURL == url { expandedURL = nil }
        selection.remove(url)
        if selectionAnchor == url { selectionAnchor = selection.first }
        try? FileManager.default.removeItem(at: url)
        open.removeAll { $0.url == url }
        done.removeAll { $0.url == url }
        captureOrderFromItems()
        if recordUndo { finishUndoStep() }
    }

    private func reload() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: orderURL),
           let stored = try? JSONDecoder().decode(TaskOrder.self, from: data) {
            order = stored
        }
        let urls = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { $0.pathExtension.lowercased() == "rtf" }
        let items = urls.compactMap(readTask)
        open = arrange(items.filter { !$0.done }, names: order.open)
        done = arrange(items.filter(\.done), names: order.done)
    }

    private func arrange(_ items: [TaskItem], names: [String]) -> [TaskItem] {
        items.sorted { lhs, rhs in
            let left = names.firstIndex(of: lhs.url.lastPathComponent) ?? Int.max
            let right = names.firstIndex(of: rhs.url.lastPathComponent) ?? Int.max
            if left != right { return left < right }
            return lhs.modified > rhs.modified
        }
    }

    private func item(_ url: URL) -> TaskItem? {
        open.first { $0.url == url } ?? done.first { $0.url == url }
    }

    private func update(_ url: URL, _ change: (inout TaskItem) -> Void) {
        if let index = open.firstIndex(where: { $0.url == url }) {
            change(&open[index])
        } else if let index = done.firstIndex(where: { $0.url == url }) {
            change(&done[index])
        }
    }

    private func shiftList(_ items: inout [TaskItem], _ url: URL, down: Bool) -> Bool {
        guard let index = items.firstIndex(where: { $0.url == url }) else { return false }
        let next = down ? index + 1 : index - 1
        guard items.indices.contains(next) else { return false }
        items.swapAt(index, next)
        return true
    }

    private func captureOrderFromItems() {
        order.open = open.map { $0.url.lastPathComponent }
        order.done = done.map { $0.url.lastPathComponent }
        persistOrder()
    }

    private func persistOrder() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(order) else { return }
        try? data.write(to: orderURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: orderURL.path)
    }

    func setTint(_ url: URL, _ tint: TaskTint) {
        guard let item = item(url), !item.done else { return }
        let next: TaskTint? = item.tint == tint ? nil : tint
        prepareUndo()
        do {
            try write(item.text, to: item.url, title: item.customTitle, done: false, csv: item.isCSV, tint: next, preserveDate: item.modified)
        } catch {
            cancelUndoStep()
            return
        }
        update(url) { $0.tint = next }
        finishUndoStep()
    }

    func select(_ url: URL, extending: Bool, toggling: Bool) {
        if toggling {
            if selection.contains(url) {
                selection.remove(url)
            } else {
                selection.insert(url)
            }
            selectionAnchor = url
            return
        }
        if extending {
            let anchor = selectionAnchor ?? selection.first ?? url
            let rows = open.map(\.url) + done.map(\.url)
            if let start = rows.firstIndex(of: anchor), let end = rows.firstIndex(of: url) {
                selection = Set(rows[min(start, end)...max(start, end)])
                return
            }
        }
        selectOnly(url)
    }

    func selectOnly(_ url: URL) {
        selection = [url]
        selectionAnchor = url
    }

    func beginReorder() {
        prepareUndo()
        reorderUndo = pendingUndo != nil
    }

    func endReorder(moved: Bool) {
        guard reorderUndo else { return }
        reorderUndo = false
        if moved {
            finishUndoStep()
        } else {
            cancelUndoStep()
        }
    }

    func undo() {
        flush()
        guard let step = undoStack.popLast() else { return }
        push(&redoStack, opposite(of: step))
        applyingUndo = true
        restore(step)
        applyingUndo = false
    }

    func redo() {
        flush()
        guard let step = redoStack.popLast() else { return }
        push(&undoStack, opposite(of: step))
        applyingUndo = true
        restore(step)
        applyingUndo = false
    }

    private func sealEditUndo() {
        guard editUndoOpen else { return }
        editUndoOpen = false
        if editChanged {
            editChanged = false
            finishUndoStep()
        } else {
            editChanged = false
            cancelUndoStep()
        }
    }

    private func prepareUndo() {
        guard !applyingUndo else { return }
        if editUndoOpen { sealEditUndo() }
        guard pendingUndo == nil else { return }
        pendingUndo = captureStep()
    }

    private func finishUndoStep() {
        guard !applyingUndo, let step = pendingUndo else { return }
        pendingUndo = nil
        push(&undoStack, step)
        redoStack.removeAll()
    }

    private func cancelUndoStep() {
        pendingUndo = nil
    }

    private func push(_ stack: inout [TaskStep], _ step: TaskStep) {
        stack.append(step)
        if stack.count > 40 { stack.removeFirst() }
    }

    private func opposite(of step: TaskStep) -> TaskStep {
        var opposite = captureStep()
        if let note = step.noteToRemove, let data = try? Data(contentsOf: note) {
            let modified = (try? note.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            opposite.noteToRestore = TaskNoteFile(url: note, data: data, modified: modified)
        }
        if let note = step.noteToRestore {
            opposite.noteToRemove = note.url
        }
        return opposite
    }

    private func captureStep() -> TaskStep {
        var files: [String: Data] = [:]
        var dates: [String: Date] = [:]
        let urls = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { $0.pathExtension.lowercased() == "rtf" }
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            files[url.lastPathComponent] = data
            dates[url.lastPathComponent] = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        }
        return TaskStep(files: files, dates: dates, order: order)
    }

    private func restore(_ step: TaskStep) {
        saveTask?.cancel()
        saveTask = nil
        pendingEdit = nil
        editUndoOpen = false
        editChanged = false
        pendingUndo = nil
        editingURL = nil
        expandedURL = nil
        let current = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []).filter { $0.pathExtension.lowercased() == "rtf" }
        for url in current where step.files[url.lastPathComponent] == nil {
            try? FileManager.default.removeItem(at: url)
        }
        for (name, data) in step.files {
            let url = directory.appendingPathComponent(name)
            try? data.write(to: url, options: .atomic)
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            if let date = step.dates[name] {
                attributes[.modificationDate] = date
            }
            try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
        }
        order = step.order
        persistOrder()
        if let note = step.noteToRemove {
            try? FileManager.default.removeItem(at: note)
        }
        if let note = step.noteToRestore {
            try? note.data.write(to: note.url, options: .atomic)
            try? FileManager.default.setAttributes([
                .posixPermissions: 0o600,
                .modificationDate: note.modified,
            ], ofItemAtPath: note.url.path)
        }
        if step.noteToRemove != nil || step.noteToRestore != nil {
            NotesStore.shared.reload()
        }
        reload()
        let known = Set((open + done).map(\.url))
        selection = selection.intersection(known)
        if let selectionAnchor, !known.contains(selectionAnchor) {
            self.selectionAnchor = selection.first
        }
    }

    private func uniqueURL(base: String) -> URL {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let name = cleaned.isEmpty ? "Untitled" : cleaned
        var candidate = directory.appendingPathComponent("\(name).rtf")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) \(number).rtf")
            number += 1
        }
        return candidate
    }

    private func readTask(_ url: URL) -> TaskItem? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let parsed = Self.parse(data)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return TaskItem(
            url: url,
            customTitle: parsed.title,
            modified: modified,
            done: parsed.done,
            isCSV: parsed.csv,
            tint: parsed.done ? nil : parsed.tint,
            text: parsed.text
        )
    }

    private func write(_ text: NSAttributedString, to url: URL, title: String?, done: Bool, csv: Bool, tint: TaskTint?, preserveDate: Date?) throws {
        let cleaned = NoteInk.removingAutomaticForeground(text)
        let range = NSRange(location: 0, length: cleaned.length)
        var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [
            .documentType: NSAttributedString.DocumentType.rtf,
        ]
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            attributes[.title] = title
        }
        var keywords: [String] = []
        if done { keywords.append(Self.doneKeyword) }
        if csv { keywords.append(Self.csvKeyword) }
        if !done, let tint { keywords.append(tint.keyword) }
        if !keywords.isEmpty {
            attributes[.keywords] = keywords
        }
        let rtf = try cleaned.data(from: range, documentAttributes: attributes)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try rtf.write(to: url, options: .atomic)
        var fileAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        if let preserveDate {
            fileAttributes[.modificationDate] = preserveDate
        }
        try FileManager.default.setAttributes(fileAttributes, ofItemAtPath: url.path)
    }

    private static let doneKeyword = "idxr-task-done"
    private static let csvKeyword = "idxr-csv"

    private static func parse(_ data: Data) -> (text: NSAttributedString, title: String?, done: Bool, csv: Bool, tint: TaskTint?) {
        let fallback = NSAttributedString(string: "")
        if data.starts(with: Data("{\\rtf".utf8)) {
            var document: NSDictionary?
            if let rich = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: &document
            ) {
                let keywords = documentKeywords(document)
                let title = (document?[NSAttributedString.DocumentAttributeKey.title] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let done = keywords.contains(doneKeyword)
                return (
                    NoteInk.adoptingSystemTextColor(rich),
                    title?.isEmpty == false ? title : nil,
                    done,
                    keywords.contains(csvKeyword),
                    done ? nil : TaskTint.matching(keywords)
                )
            }
        }
        if let plain = String(data: data, encoding: .utf8) {
            return (NSAttributedString(string: plain), nil, false, false, nil)
        }
        return (fallback, nil, false, false, nil)
    }

    private static func documentKeywords(_ document: NSDictionary?) -> [String] {
        guard let keywords = document?[NSAttributedString.DocumentAttributeKey.keywords] else { return [] }
        if let list = keywords as? [String] { return list }
        if let list = keywords as? [Any] { return list.map { String(describing: $0) } }
        return []
    }
}

private struct PendingEdit {
    var url: URL
    var title: String
    var text: NSAttributedString
    var priorTitle: String
    var priorText: NSAttributedString
}

private struct TaskNoteFile {
    var url: URL
    var data: Data
    var modified: Date
}

private struct TaskStep {
    var files: [String: Data]
    var dates: [String: Date]
    var order: TaskOrder
    var noteToRemove: URL?
    var noteToRestore: TaskNoteFile?
}

private struct TaskOrder: Codable {
    var open: [String] = []
    var done: [String] = []
}

private enum TaskText {
    static func heading(_ text: NSAttributedString) -> String {
        let line = text.string.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? "Untitled" : line
    }

    static func isEmpty(_ text: NSAttributedString) -> Bool {
        text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// One short line of the task body, or nil when the task has no extra text.
    static func brief(_ task: TaskItem) -> String? {
        let raw: String
        if task.isCSV {
            let line = NoteCSV.preview(task.text.string)
            raw = line == "No additional text" ? "" : line
        } else if task.customTitle != nil {
            raw = task.text.string.replacingOccurrences(of: "\n", with: " ")
        } else {
            raw = task.text.string.components(separatedBy: "\n").dropFirst().joined(separator: " ")
        }
        let words = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        if words.count <= 80 { return words }
        return String(words.prefix(80)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

private struct TaskHeightKey: PreferenceKey {
    static var defaultValue: [URL: CGFloat] = [:]
    static func reduce(value: inout [URL: CGFloat], nextValue: () -> [URL: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct TaskCheckboxKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct TaskColorKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct TaskRowDrag<G: Gesture>: ViewModifier {
    var enabled: Bool
    var gesture: G

    func body(content: Content) -> some View {
        if enabled {
            content.simultaneousGesture(gesture)
        } else {
            content
        }
    }
}

struct TasksView: View {
    @ObservedObject private var store = TasksStore.shared
    @State private var draft = ""
    @State private var rowHeights: [URL: CGFloat] = [:]
    @State private var checkboxFrames: [URL: CGRect] = [:]
    @State private var colorFrames: [URL: CGRect] = [:]
    @State private var colorTray: URL?
    @State private var dragSteps = 0
    @State private var dragStride: CGFloat = 0
    @State private var keyMonitor: Any?
    @State private var pendingClick: (url: URL, zone: TaskClickZone, task: Task<Void, Never>)?

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        TextField("Add a task", text: $draft)
                            .textFieldStyle(.plain)
                            .onSubmit(addDraft)
                        Button(action: addDraft) {
                            Image(systemName: "return")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 16)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Press Return to add the task")
                        .accessibilityLabel("Add task")
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 8)

                    ForEach(store.open) { task in
                        taskBlock(task)
                    }

                    if !store.done.isEmpty {
                        Text("Done")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                            .padding(.bottom, 4)
                        ForEach(store.done) { task in
                            taskBlock(task)
                        }
                    }

                    // Only the leftover page below tasks dismisses — never taps inside a task row.
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            colorTray = nil
                            store.clearPage()
                        }
                }
                .frame(maxWidth: .infinity, minHeight: page.size.height, alignment: .topLeading)
            }
            .defaultScrollAnchor(.top)
            .coordinateSpace(name: "taskList")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("Tasks")
        .onPreferenceChange(TaskHeightKey.self) { rowHeights = $0 }
        .onPreferenceChange(TaskCheckboxKey.self) { checkboxFrames = $0 }
        .onPreferenceChange(TaskColorKey.self) { colorFrames = $0 }
        .onChange(of: store.editingURL) { _, url in
            guard let url, store.editTarget == .details else { return }
            focusDetails(isCSV: taskItem(url)?.isCSV == true)
        }
        .onChange(of: store.editTarget) { _, target in
            guard store.editingURL != nil, target == .details else { return }
            focusDetails(isCSV: taskItem(store.editingURL!)?.isCSV == true)
        }
        .onChange(of: store.detailFocus) { _, _ in
            guard store.editingURL != nil, store.editTarget == .details else { return }
            focusDetails(isCSV: taskItem(store.editingURL!)?.isCSV == true)
        }
        .onAppear { installDeleteMonitor() }
        .onDisappear {
            store.flush()
            removeDeleteMonitor()
        }
    }

    private func addDraft() {
        store.add(named: draft)
        draft = ""
    }

    private func taskBlock(_ task: TaskItem) -> some View {
        let expanded = store.expandedURL == task.url
        let editing = store.editingURL == task.url
        return VStack(alignment: .leading, spacing: 0) {
            taskHeader(task)
            if expanded {
                taskBody(task)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Absorb empty-area taps inside the open task so the page dismisser cannot close it.
                        colorTray = nil
                        if editing {
                            store.focusEdit(.details)
                        }
                    }
            }
        }
        .contentShape(Rectangle())
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: TaskHeightKey.self, value: [task.url: proxy.size.height])
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
        .animation(nil, value: expanded)
        .contextMenu {
            Button {
                store.edit(task.url, target: .name)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button {
                store.deleteFromMenu(task.url)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                store.moveToNote(task.url)
            } label: {
                Label("Move to Note", systemImage: "note.text")
            }
        }
    }

    private func taskItem(_ url: URL) -> TaskItem? {
        store.open.first { $0.url == url } ?? store.done.first { $0.url == url }
    }

    private func taskHeader(_ task: TaskItem) -> some View {
        let editing = store.editingURL == task.url
        let preview = store.expandedURL == task.url ? nil : TaskText.brief(task)
        return HStack(alignment: preview == nil ? .center : .top, spacing: 10) {
            Button {
                colorTray = nil
                store.toggleDone(task.url)
            } label: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(task.done ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(task.done ? "Mark Not Done" : "Mark Done")
            .accessibilityLabel(task.done ? "Mark not done" : "Mark done")
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: TaskCheckboxKey.self,
                        value: [task.url: proxy.frame(in: .named("taskList"))]
                    )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if editing, store.editTarget == .name {
                        TaskNameField(
                            text: $store.draftTitle,
                            focused: true,
                            onSubmit: { store.requestCollapse() },
                            onEdit: { store.titleChanged() }
                        )
                    } else if editing {
                        Text(store.draftTitle)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.focusEdit(.name)
                            }
                    } else {
                        Text(task.title)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if !task.done {
                        taskColors(task)
                    }
                    Text(task.modified.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let preview {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            ZStack {
                if let tint = task.tint, !task.done {
                    tint.fill
                } else if store.selection.contains(task.url) {
                    Color.primary.opacity(0.04)
                }
                if task.tint != nil, !task.done, store.selection.contains(task.url) {
                    Color.primary.opacity(0.08)
                }
            }
        }
        .modifier(TaskRowDrag(enabled: !editing, gesture: rowDrag(task.url)))
    }

    private func taskColors(_ task: TaskItem) -> some View {
        let open = colorTray == task.url
        let chip: CGFloat = 20
        let gap: CGFloat = 4
        let count = CGFloat(TaskTint.allCases.count)
        let width = count * chip + (count - 1) * gap + 12
        return HStack(spacing: 2) {
            HStack(spacing: gap) {
                ForEach(TaskTint.allCases) { tint in
                    Button {
                        store.setTint(task.url, tint)
                        colorTray = nil
                    } label: {
                        Circle()
                            .fill(tint.swatch)
                            .frame(width: 12, height: 12)
                            .overlay {
                                Circle().strokeBorder(
                                    task.tint == tint ? Color.primary : Color.primary.opacity(0.28),
                                    lineWidth: task.tint == tint ? 1.5 : 0.5
                                )
                            }
                            .frame(width: chip, height: chip)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(tint.title)
                    .accessibilityLabel(tint.title)
                }
            }
            .padding(.horizontal, 6)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.2), lineWidth: 1)
            }
            .frame(width: open ? width : 0, alignment: .trailing)
            .clipped()
            .allowsHitTesting(open)
            .animation(.easeInOut(duration: 0.18), value: open)

            Button {
                colorTray = colorTray == task.url ? nil : task.url
            } label: {
                Circle()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 12, height: 12)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Highlight")
            .accessibilityLabel("Highlight")
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: TaskColorKey.self,
                    value: [task.url: proxy.frame(in: .named("taskList"))]
                )
            }
        }
    }

    @ViewBuilder
    private func taskBody(_ task: TaskItem) -> some View {
        let editing = store.editingURL == task.url
        let source = editing ? store.draftText : task.text
        Group {
            if task.isCSV {
                CSVNoteGrid(
                    text: source,
                    editable: editing,
                    detailFocus: store.detailFocus,
                    onBeginEditing: {
                        if editing { store.focusEdit(.details) }
                    },
                    onTextChange: { updated in
                        store.textChanged(updated)
                    }
                )
                .frame(maxHeight: 320)
            } else if !editing, TaskText.isEmpty(source) {
                Text("No additional text")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if editing {
                        NoteFormatBar(
                            bridge: store.bridge,
                            dateText: task.modified.idxrStamp,
                            onDone: { store.requestCollapse() }
                        )
                    }
                    RichTextEditor(
                        text: source,
                        bridge: store.bridge,
                        editable: editing,
                        onBeginEditing: {
                            if editing { store.focusEdit(.details) }
                        },
                        onTextChange: { updated in
                            store.textChanged(updated)
                        }
                    )
                    .frame(height: 200)
                }
            }
        }
        .overlay {
            if !editing {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(detailsClick(task.url))
            }
        }
    }

    private func focusDetails(isCSV: Bool) {
        func place(attempt: Int) {
            guard store.editTarget == .details, store.editingURL != nil else { return }
            if !isCSV, let textView = store.bridge.textView, textView.isEditable, textView.window != nil {
                textView.window?.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
                textView.scrollRangeToVisible(NSRange(location: end, length: 0))
                return
            }
            if isCSV, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                let end = (editor.string as NSString).length
                if editor.selectedRange().length == end, end > 0 {
                    editor.setSelectedRange(NSRange(location: end, length: 0))
                }
                return
            }
            guard attempt < 8 else { return }
            DispatchQueue.main.async {
                place(attempt: attempt + 1)
            }
        }
        DispatchQueue.main.async {
            place(attempt: 0)
        }
    }

    private func rowDrag(_ url: URL) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("taskList"))
            .onChanged { value in
                guard !rowPressIgnored(url, value.startLocation) else { return }
                follow(url, distance: value.location.y - value.startLocation.y)
            }
            .onEnded { value in
                let distance = value.location.y - value.startLocation.y
                if !rowPressIgnored(url, value.startLocation), dragSteps == 0, abs(distance) < 6 {
                    registerClick(url, zone: .head)
                }
                store.endReorder(moved: dragSteps != 0)
                dragSteps = 0
                dragStride = 0
            }
    }

    private func rowPressIgnored(_ url: URL, _ point: CGPoint) -> Bool {
        checkboxFrames[url]?.contains(point) == true || colorFrames[url]?.contains(point) == true
    }

    private func detailsClick(_ url: URL) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("taskList"))
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if moved < 6 {
                    registerClick(url, zone: .details)
                }
            }
    }

    private func registerClick(_ url: URL, zone: TaskClickZone) {
        colorTray = nil
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let extending = flags.contains(.shift)
        let toggling = flags.contains(.command)
        pendingClick?.task.cancel()
        if extending || toggling {
            pendingClick = nil
            store.select(url, extending: extending, toggling: toggling && !extending)
            if store.expandedURL != nil || store.editingURL != nil {
                store.closeDetails()
            }
            return
        }
        if let pendingClick, pendingClick.url == url, pendingClick.zone == zone {
            self.pendingClick = nil
            store.edit(url, target: zone == .head ? .name : .details)
            return
        }
        let sole = store.selection == [url]
        if !sole {
            store.selectOnly(url)
            if store.expandedURL != nil || store.editingURL != nil {
                store.closeDetails()
            }
        }
        let delay = UInt64(NSEvent.doubleClickInterval * 1_000_000_000)
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            pendingClick = nil
            if !sole || zone == .details { return }
            store.expand(url)
        }
        pendingClick = (url, zone, task)
    }

    private func follow(_ url: URL, distance: CGFloat) {
        if dragStride == 0 {
            dragStride = max(rowHeights[url] ?? 44, 36)
        }
        let lead: CGFloat = 6
        guard abs(distance) >= lead else { return }
        pendingClick?.task.cancel()
        pendingClick = nil
        let steps = 1 + Int((abs(distance) - lead) / dragStride)
        let wanted = distance < 0 ? -steps : steps
        guard wanted != dragSteps else { return }
        let movingDown = wanted > dragSteps
        if dragSteps == 0 {
            store.beginReorder()
        }
        if store.shift(url, down: movingDown) {
            dragSteps += movingDown ? 1 : -1
        }
    }

    private func installDeleteMonitor() {
        removeDeleteMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let window = event.window, window === NSApp.mainWindow, window.sheets.isEmpty else { return event }
            let typing = window.firstResponder is NSTextView || window.firstResponder is NSTextField
            let stepped = (flags.contains(.command) || flags.contains(.control)) && flags.isDisjoint(with: [.option, .shift])
            if stepped, !typing, event.keyCode == 6 {
                store.undo()
                return nil
            }
            if stepped, !typing, event.keyCode == 16 {
                store.redo()
                return nil
            }
            let isDelete = event.keyCode == 51 || event.keyCode == 117
            guard isDelete, flags.isDisjoint(with: [.command, .option, .control, .shift]) else { return event }
            if typing { return event }
            guard !store.selection.isEmpty else { return event }
            store.deleteSelected()
            return nil
        }
    }

    private func removeDeleteMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

private struct TaskNameField: NSViewRepresentable {
    @Binding var text: String
    var focused: Bool
    var onSubmit: () -> Void
    var onEdit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> CaretTextField {
        let field = CaretTextField(string: text)
        field.placeholderString = "Name"
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        // Default is true — leaving the subject for the description would fire action and collapse.
        field.cell?.sendsActionOnEndEditing = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        return field
    }

    func updateNSView(_ field: CaretTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
        // Only force focus when it newly becomes the edit target — never on every refresh.
        if focused {
            if !context.coordinator.didForceFocus {
                context.coordinator.didForceFocus = true
                if field.window?.firstResponder !== field.currentEditor() {
                    if field.window == nil {
                        DispatchQueue.main.async {
                            guard context.coordinator.parent.focused, field.window != nil else { return }
                            field.window?.makeFirstResponder(field)
                        }
                    } else {
                        field.window?.makeFirstResponder(field)
                    }
                }
            }
        } else {
            context.coordinator.didForceFocus = false
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TaskNameField
        var didForceFocus = false

        init(_ parent: TaskNameField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
            parent.onEdit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }

        @objc func submit(_ sender: Any?) {
            parent.onSubmit()
        }
    }
}

private final class CaretTextField: NSTextField {
    override func selectText(_ sender: Any?) {
        super.selectText(sender)
        let end = (stringValue as NSString).length
        currentEditor()?.selectedRange = NSRange(location: end, length: 0)
    }
}
