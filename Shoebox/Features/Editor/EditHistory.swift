import Foundation

/// Undo and Redo for one editing session, as in Photos' editor: every discrete
/// action is one step, and a continuous gesture (a whole dial or slider drag, a
/// crop drag, a trim handle drag) is grouped into a single step.
///
/// The history holds earlier values of the edited state; it does not know where
/// they came from. Owners report each change with `didChange(from:to:)` and bracket
/// gestures with `beginGroup` / `endGroup`. Pure value type: unit-tested.
nonisolated struct EditHistory<Value: Equatable & Sendable>: Sendable {
    private(set) var undoStack: [Value] = []
    private(set) var redoStack: [Value] = []
    private var groupStart: Value?
    private var groupDepth = 0
    /// Oldest steps are forgotten past this many.
    let limit: Int

    init(limit: Int = 100) {
        self.limit = max(limit, 1)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isGrouping: Bool { groupDepth > 0 }

    /// The state changed from `old` to `new`. Outside a group that is one step (and the
    /// redo steps are gone, as after any new change); inside one it is part of the group.
    mutating func didChange(from old: Value, to new: Value) {
        guard old != new, groupDepth == 0 else { return }
        push(old)
    }

    /// A gesture starts with the state at `current`. Groups nest; the outermost counts.
    mutating func beginGroup(_ current: Value) {
        if groupDepth == 0 { groupStart = current }
        groupDepth += 1
    }

    /// The gesture ended at `current`: one step, if it changed anything at all.
    mutating func endGroup(_ current: Value) {
        guard groupDepth > 0 else { return }
        groupDepth -= 1
        guard groupDepth == 0, let start = groupStart else { return }
        groupStart = nil
        if start != current { push(start) }
    }

    /// The state to go back to from `current`, or nil when there is nothing to undo.
    /// An unfinished group is closed first, so it can be undone as a whole.
    mutating func undo(from current: Value) -> Value? {
        closeOpenGroup(current)
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    /// The state to go forward to from `current`, or nil when there is nothing to redo.
    mutating func redo(from current: Value) -> Value? {
        closeOpenGroup(current)
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    /// Forgets everything (the editor closed).
    mutating func clear() {
        undoStack = []
        redoStack = []
        groupStart = nil
        groupDepth = 0
    }

    private mutating func closeOpenGroup(_ current: Value) {
        guard groupDepth > 0 else { return }
        groupDepth = 1
        endGroup(current)
    }

    private mutating func push(_ value: Value) {
        undoStack.append(value)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }
}
