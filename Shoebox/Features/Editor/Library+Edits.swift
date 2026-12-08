import Foundation

/// Edit entry points for the rest of the app (viewer, Save as Copy).
extension Library {
    /// The "Edited" flag: true when `item` is shown with an edit recipe applied.
    func isEdited(_ item: MediaItem) -> Bool {
        EditStore.shared.isEdited(item)
    }

    /// Revert to Original from outside the editor (e.g. the viewer's menu).
    func revertEdits(of item: MediaItem) {
        EditStore.shared.revert(item)
    }

    /// Renders the full-resolution edited photo into a temporary file (for Save as
    /// Copy). nil when the item is unedited, disconnected or unreadable. The caller
    /// owns the file and should delete it (or its folder) when done.
    func renderEditedImage(for item: MediaItem) async -> EditedImageFile? {
        guard item.kind == .photo, let recipe = EditStore.shared.recipe(for: item), let url = url(for: item) else { return nil }
        return await EditImageIO.renderEditedImage(sourceURL: url, recipe: recipe)
    }
}
