import CoreGraphics
import CoreImage
import Foundation
import Observation

/// A tool of the Adjust dial: Auto, then every slider of the dial.
nonisolated enum EditorTool: Hashable, Identifiable, Sendable {
    case auto
    case adjustment(EditAdjustment)

    static let all: [EditorTool] = [.auto] + EditAdjustment.dial.map { .adjustment($0) }

    var id: String {
        switch self {
        case .auto: "auto"
        case .adjustment(let adjustment): adjustment.rawValue
        }
    }

    var title: String {
        switch self {
        case .auto: "Auto"
        case .adjustment(let adjustment): adjustment.title
        }
    }

    var symbol: String {
        switch self {
        case .auto: "wand.and.sparkles"
        case .adjustment(let adjustment): adjustment.symbol
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .auto: 0...1
        case .adjustment(let adjustment): adjustment.range
        }
    }
}

/// State of one editing session. The recipe is only stored when the user taps Done.
@Observable
final class EditorModel {
    enum Mode: String, CaseIterable, Identifiable {
        case adjust
        case filters
        case crop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .adjust: "Adjust"
            case .filters: "Filters"
            case .crop: "Crop"
            }
        }

        var symbol: String {
            switch self {
            case .adjust: "dial.min"
            case .filters: "camera.filters"
            case .crop: "crop.rotate"
            }
        }
    }

    enum LoadState: Equatable {
        case loading
        case ready
        case notEditable(String)
    }

    let item: MediaItem
    let store: EditStore
    /// What was stored when the editor opened (identity when unedited).
    let initialRecipe: EditRecipe
    let hadSavedEdit: Bool

    var mode: Mode = .adjust {
        didSet {
            guard mode != oldValue else { return }
            if mode != .crop { cropAnchor = nil }
            if mode == .filters { refreshFilterThumbnails() }
        }
    }

    var recipe: EditRecipe {
        didSet {
            guard recipe != oldValue else { return }
            if !isRestoringHistory { history.didChange(from: oldValue, to: recipe) }
            if Self.canvasRecipe(recipe) == Self.canvasRecipe(oldValue), preview != nil, renderTask == nil {
                // Only the crop changed: the canvas stays, shown with the new crop at once.
                previewCrop = recipe.crop ?? .full
            } else {
                scheduleRender()
            }
            onRecipeChange?(oldValue, recipe)
        }
    }

    /// Told of every change to the recipe (the video editor keeps its player in step).
    @ObservationIgnored var onRecipeChange: ((EditRecipe, EditRecipe) -> Void)?

    /// Undo / Redo of this session; gone when the editor closes.
    private(set) var history = EditHistory<EditRecipe>()

    var selectedTool: EditorTool = .auto
    /// Press and hold on the photo: show the original.
    var showsOriginal = false
    /// A crop handle is being dragged: the page turns plain white or black and the
    /// picture outside the box shows through, as in Photos.
    var isDraggingCrop = false
    /// In Crop the canvas fits the crop box to the room it has. While a handle is dragged,
    /// and for a moment after, it stays fitted to the crop the drag began with (the picture
    /// holds still under the moving box); then it zooms to fit the new crop, as Photos does.
    var cropAnchor: EditCropRect?

    private(set) var state = LoadState.loading
    /// The unedited photo at preview size, orientation applied.
    private(set) var original: CGImage?
    /// The recipe applied to `original` without the crop rectangle (the whole canvas).
    /// Every mode shows this one image: outside Crop scaled and clipped to `previewCrop`,
    /// so going into and out of Crop is one continuous zoom.
    private(set) var preview: CGImage?
    /// The crop of the recipe `preview` was rendered with (so the two always agree).
    private(set) var previewCrop = EditCropRect.full
    private(set) var filterThumbnails: [EditFilter: CGImage] = [:]
    private(set) var isComputingAuto = false
    /// The Mac's Adjust groups whose Auto is being worked out.
    private(set) var autoGroupsInProgress: Set<EditAdjustment.Group> = []

    @ObservationIgnored private var isRestoringHistory = false
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var needsRender = false
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    /// The photo at filter-tile size, the source of the filter tiles and the Mac's preview
    /// strips (observed, so the strips render once it is ready).
    private(set) var thumbnailSource: CGImage?

    /// The picture already on screen when the editor opened (the viewer's, edits applied),
    /// shown until the editor's own render is ready so the photo doesn't blink or jump.
    @ObservationIgnored let placeholder: CGImage?

    /// Opened from the Mac viewer: where the viewer's page was, in window coordinates. The
    /// canvas draws the photo fitted there first (`isAtHandoff`), exactly where the viewer had
    /// it, then moves it to its place in the editor; closing moves it back.
    @ObservationIgnored let handoffFrame: CGRect?
    /// The photo is drawn at `handoffFrame` (opening, until the canvas first shows; closing).
    var isAtHandoff: Bool

    init(item: MediaItem, store: EditStore = .shared, placeholder: CGImage? = nil, handoffFrame: CGRect? = nil) {
        self.item = item
        self.store = store
        self.placeholder = placeholder
        self.handoffFrame = handoffFrame
        self.isAtHandoff = handoffFrame != nil
        let saved = store.recipe(for: item)
        self.initialRecipe = saved ?? EditRecipe()
        self.hadSavedEdit = saved != nil
        self.recipe = saved ?? EditRecipe()
    }

    var hasChanges: Bool { recipe != initialRecipe }

    /// Revert to Original is offered for a photo that has a stored edit (unsaved changes
    /// are simply cancelled), as in Photos.
    var canRevert: Bool { hadSavedEdit }

    /// Pixel size of `original`'s canvas (after quarter turns), for crop aspect maths.
    var canvasSize: CGSize {
        guard let original else { return CGSize(width: 1, height: 1) }
        return EditGeometry.canvasSize(source: CGSize(width: original.width, height: original.height), recipe: recipe)
    }

    var cropUnitRatio: Double? {
        recipe.cropAspect.pixelRatio(canvas: canvasSize, portrait: recipe.cropPortrait)
            .map { EditGeometry.unitRatio(pixelRatio: $0, canvas: canvasSize) }
    }

    // MARK: Loading

    func load(library: Library, maxPixelSize: Int) async {
        guard state == .loading else { return }
        guard item.kind == .photo else {
            state = .notEditable("Editing videos isn’t available yet.")
            return
        }
        guard let url = library.url(for: item) else {
            state = .notEditable("The drive with this photo isn’t connected.")
            return
        }
        guard let decoded = await ViewerImageDecoder.decode(url: url, maxPixelSize: maxPixelSize) else {
            if !Task.isCancelled { state = .notEditable("This photo can’t be edited.") }
            return
        }
        original = decoded.image
        state = .ready
        thumbnailSource = await Self.downscaled(decoded.image, longSide: Metrics.Editor.Pixels.filterThumbnailSource)
        scheduleRender()
        if mode == .filters { refreshFilterThumbnails() }
    }

    /// Videos: edits a frame of the video (the video editor grabs it at the playhead).
    /// The first call makes the editor ready; later ones swap the frame, keeping the recipe.
    func load(frame: CGImage) async {
        original = frame
        if case .loading = state { state = .ready }
        thumbnailSource = await Self.downscaled(frame, longSide: Metrics.Editor.Pixels.filterThumbnailSource)
        scheduleRender()
        if mode == .filters { refreshFilterThumbnails() }
    }

    // MARK: Editing

    /// Switched off with a tap on its button: shown dimmed, rendered without it, value kept.
    func isOff(_ tool: EditorTool) -> Bool {
        switch tool {
        case .auto: recipe.auto != nil && recipe.autoDisabled
        case .adjustment(let adjustment): !recipe.isEnabled(adjustment)
        }
    }

    /// A tap on the already selected tool button, as in Photos: switches the tool off
    /// (keeping its value) or back on. A tool at 0 has nothing to switch; Auto that was
    /// never applied is applied.
    func toggle(_ tool: EditorTool) {
        switch tool {
        case .auto:
            if recipe.auto == nil {
                applyAuto()
            } else {
                recipe.autoDisabled.toggle()
            }
        case .adjustment(let adjustment):
            recipe.toggleEnabled(adjustment)
        }
    }

    func value(of tool: EditorTool) -> Double {
        switch tool {
        case .auto: recipe.auto == nil ? 0 : recipe.autoIntensity
        case .adjustment(let adjustment): recipe[adjustment]
        }
    }

    func setValue(_ value: Double, for tool: EditorTool) {
        switch tool {
        case .auto:
            guard recipe.auto != nil, !recipe.autoDisabled else { return }
            recipe.autoIntensity = min(max(value, 0), 1)
        case .adjustment(let adjustment):
            recipe[adjustment] = value
        }
    }

    /// Applies Auto: asks Core Image once, then keeps its answer in the recipe, switched on.
    /// Already applied, it is only switched (back) on.
    func applyAuto() {
        if recipe.auto != nil {
            recipe.autoDisabled = false
            return
        }
        guard let original, !isComputingAuto else { return }
        isComputingAuto = true
        Task {
            let auto = await Self.computeAuto(original)
            isComputingAuto = false
            change {
                recipe.auto = auto
                recipe.autoIntensity = 1
                recipe.autoDisabled = false
            }
        }
    }

    // MARK: Adjust groups (Mac)

    /// The group's sliders that have a value (switched on or off).
    private func setAdjustments(in group: EditAdjustment.Group) -> [EditAdjustment] {
        group.adjustments.filter { recipe.adjustments[$0] != nil }
    }

    /// The group has something to switch off or on.
    func canToggle(_ group: EditAdjustment.Group) -> Bool { !setAdjustments(in: group).isEmpty }

    /// Every set slider of the group is switched off.
    func isOff(_ group: EditAdjustment.Group) -> Bool {
        let set = setAdjustments(in: group)
        return !set.isEmpty && set.allSatisfy { !recipe.isEnabled($0) }
    }

    /// The group's checkmark, as in Photos for Mac: switches all its set sliders off (values
    /// kept), or back on. One Undo step.
    func toggle(_ group: EditAdjustment.Group) {
        let switchOn = isOff(group)
        change {
            for adjustment in setAdjustments(in: group) {
                if switchOn {
                    recipe.disabledAdjustments.remove(adjustment)
                } else {
                    recipe.disabledAdjustments.insert(adjustment)
                }
            }
        }
    }

    /// The group's Revert: every slider of the group back to 0 (and on). One Undo step.
    func revert(_ group: EditAdjustment.Group) {
        change {
            for adjustment in group.adjustments { recipe[adjustment] = 0 }
        }
    }

    /// The group's Auto button: sets its sliders from the photo's own averages.
    func applyAuto(_ group: EditAdjustment.Group) {
        guard group.hasAuto, let original, !autoGroupsInProgress.contains(group) else { return }
        autoGroupsInProgress.insert(group)
        Task {
            let values = await Self.computeAuto(group, original)
            autoGroupsInProgress.remove(group)
            change {
                for (adjustment, value) in values {
                    recipe[adjustment] = value
                    recipe.disabledAdjustments.remove(adjustment)
                }
            }
        }
    }

    func selectFilter(_ filter: EditFilter) {
        change {
            if recipe.filter != filter { recipe.filterIntensity = 1 }
            recipe.filter = filter
        }
    }

    // MARK: Undo

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// A continuous gesture (dial or slider drag, crop drag) starts: until `endChange`,
    /// everything it changes is one Undo step.
    func beginChange() {
        history.beginGroup(recipe)
    }

    func endChange() {
        history.endGroup(recipe)
    }

    /// Several changes to the recipe as one Undo step.
    func change(_ body: () -> Void) {
        beginChange()
        body()
        endChange()
    }

    func undo() {
        guard let previous = history.undo(from: recipe) else { return }
        restore(previous)
    }

    func redo() {
        guard let next = history.redo(from: recipe) else { return }
        restore(next)
    }

    private func restore(_ value: EditRecipe) {
        isRestoringHistory = true
        recipe = value
        isRestoringHistory = false
        if mode == .filters { refreshFilterThumbnails() }
    }

    // MARK: Crop

    var hasGeometryChanges: Bool { recipe.hasGeometryChanges || recipe.cropAspect != .freeform }

    func rotateLeft() {
        beginChange()
        defer { endChange() }
        // Flip is applied after the rotation, so on a mirrored image the turn goes the other way.
        let turn = EditRecipe.quarterTurnsPerTurn
        recipe.quarterTurns = (recipe.quarterTurns + (recipe.isFlipped ? turn - 1 : 1)) % turn
        if let crop = recipe.crop { recipe.crop = EditGeometry.rotatedLeft(crop) }
        if recipe.cropAspect.hasOrientation { recipe.cropPortrait.toggle() }
    }

    func flip() {
        beginChange()
        defer { endChange() }
        recipe.isFlipped.toggle()
        if let crop = recipe.crop { recipe.crop = EditGeometry.flipped(crop) }
    }

    func setAspect(_ aspect: CropAspect, portrait: Bool? = nil) {
        beginChange()
        defer { endChange() }
        recipe.cropAspect = aspect
        if let portrait { recipe.cropPortrait = portrait }
        guard let ratio = cropUnitRatio else { return }
        let current = recipe.crop ?? .full
        // Photos keeps as much of the current crop as the new shape allows.
        recipe.crop = EditGeometry.fit(unitRatio: ratio, in: current)
    }

    func resetGeometry() {
        beginChange()
        defer { endChange() }
        recipe.quarterTurns = 0
        recipe.isFlipped = false
        recipe.straighten = 0
        recipe.crop = nil
        recipe.cropAspect = .freeform
        recipe.cropPortrait = false
    }

    // MARK: Saving

    /// Done: stores the recipe (an identity recipe removes the stored one).
    func commit() {
        guard hasChanges else { return }
        store.save(recipe, for: item)
    }

    /// Every edit removed in the editor, as the Mac's Revert to Original does (one Undo step);
    /// Done then forgets the stored recipe.
    func clearEdits() {
        change { recipe = EditRecipe() }
    }

    /// There is an edit to revert (saved or not).
    var hasEdits: Bool { !recipe.isEmpty }

    /// Revert to Original: forgets the stored recipe.
    func revertToOriginal() {
        recipe = EditRecipe()
        store.revert(item)
    }

    // MARK: Rendering

    /// The image on screen and the crop it is shown with: the original (uncropped) while
    /// the photo is held, otherwise the rendered canvas.
    var displayed: (image: CGImage, crop: EditCropRect)? {
        if !showsOriginal, let preview { return (preview, previewCrop) }
        // The placeholder already shows the edit (and its crop); the original would not.
        if !showsOriginal, let placeholder { return (placeholder, .full) }
        return original.map { ($0, .full) }
    }

    /// The parts of the recipe the canvas image depends on (not the crop rectangle).
    private static func canvasRecipe(_ recipe: EditRecipe) -> EditRecipe {
        var canvas = recipe
        canvas.crop = nil
        canvas.cropAspect = .freeform
        canvas.cropPortrait = false
        return canvas
    }

    private func scheduleRender() {
        needsRender = true
        guard renderTask == nil, original != nil else { return }
        renderTask = Task {
            while needsRender, let original {
                needsRender = false
                let recipe = recipe
                let image = await Self.render(original, recipe: recipe, includeCrop: false)
                if let image {
                    preview = image
                    previewCrop = recipe.crop ?? .full
                }
            }
            renderTask = nil
        }
    }

    private func refreshFilterThumbnails() {
        guard let thumbnailSource else { return }
        thumbnailTask?.cancel()
        let recipe = recipe
        thumbnailTask = Task {
            let thumbnails = await Self.filterThumbnails(thumbnailSource, recipe: recipe)
            if !Task.isCancelled { filterThumbnails = thumbnails }
        }
    }

    /// The Mac's preview strips: the photo at filter-tile size with `adjustment` set to each of
    /// `values` (and switched on), everything else as it is now. Rendered off the main actor;
    /// empty until the photo has loaded or if cancelled.
    func previews(of adjustment: EditAdjustment, at values: [Double]) async -> [CGImage] {
        guard let thumbnailSource else { return [] }
        return await Self.previews(thumbnailSource, recipe: recipe, adjustment: adjustment, values: values)
    }

    @concurrent
    private static func previews(_ image: CGImage, recipe: EditRecipe, adjustment: EditAdjustment,
                                 values: [Double]) async -> [CGImage] {
        var result: [CGImage] = []
        for value in values {
            if Task.isCancelled { return [] }
            var variant = recipe
            variant[adjustment] = value
            variant.disabledAdjustments.remove(adjustment)
            guard let preview = EditRenderer.makeCGImage(EditRenderer.apply(variant, to: CIImage(cgImage: image)),
                                                         colorSpace: image.colorSpace) else { return [] }
            result.append(preview)
        }
        return result
    }

    @concurrent
    private static func render(_ image: CGImage, recipe: EditRecipe, includeCrop: Bool) async -> CGImage? {
        EditRenderer.render(image, recipe: recipe, includeCrop: includeCrop)
    }

    @concurrent
    private static func computeAuto(_ image: CGImage) async -> AutoEnhancement {
        EditRenderer.autoEnhancement(for: image)
    }

    @concurrent
    private static func computeAuto(_ group: EditAdjustment.Group, _ image: CGImage) async -> [EditAdjustment: Double] {
        guard let statistics = EditRenderer.statistics(of: image) else { return [:] }
        return EditRenderer.autoValues(for: group, statistics: statistics)
    }

    @concurrent
    private static func downscaled(_ image: CGImage, longSide: CGFloat) async -> CGImage? {
        let scale = min(1, longSide / CGFloat(max(image.width, image.height)))
        let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return EditRenderer.makeCGImage(small, colorSpace: image.colorSpace)
    }

    /// Each filter on the current adjustments and geometry, cut to a square.
    @concurrent
    private static func filterThumbnails(_ image: CGImage, recipe: EditRecipe) async -> [EditFilter: CGImage] {
        var result: [EditFilter: CGImage] = [:]
        for filter in EditFilter.allCases {
            if Task.isCancelled { break }
            var variant = recipe
            variant.filter = filter
            variant.filterIntensity = 1
            let output = EditRenderer.apply(variant, to: CIImage(cgImage: image))
            let side = min(output.extent.width, output.extent.height)
            let square = output.cropped(to: CGRect(x: output.extent.midX - side / 2, y: output.extent.midY - side / 2,
                                                   width: side, height: side))
            result[filter] = EditRenderer.makeCGImage(square, colorSpace: image.colorSpace)
        }
        return result
    }
}
