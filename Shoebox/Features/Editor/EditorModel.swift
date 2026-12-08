import CoreGraphics
import CoreImage
import Foundation
import Observation

/// A tool of the Adjust dial: Auto, then every slider.
nonisolated enum EditorTool: Hashable, Identifiable, Sendable {
    case auto
    case adjustment(EditAdjustment)

    static let all: [EditorTool] = [.auto] + EditAdjustment.allCases.map { .adjustment($0) }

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
            if mode == .filters { refreshFilterThumbnails() }
            scheduleRender()
        }
    }

    var recipe: EditRecipe {
        didSet { if recipe != oldValue { scheduleRender() } }
    }

    var selectedTool: EditorTool = .auto
    /// Press and hold on the photo: show the original.
    var showsOriginal = false

    private(set) var state = LoadState.loading
    /// The unedited photo at preview size, orientation applied.
    private(set) var original: CGImage?
    /// The recipe applied to `original`; in Crop mode without the crop rectangle.
    private(set) var preview: CGImage?
    /// Whether `preview` is the uncropped canvas (true in Crop mode).
    private(set) var previewIsCanvas = false
    private(set) var filterThumbnails: [EditFilter: CGImage] = [:]
    private(set) var isComputingAuto = false

    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var needsRender = false
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailSource: CGImage?

    init(item: MediaItem, store: EditStore = .shared) {
        self.item = item
        self.store = store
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
        thumbnailSource = await Self.downscaled(decoded.image, longSide: 220)
        scheduleRender()
        if mode == .filters { refreshFilterThumbnails() }
    }

    // MARK: Editing

    func value(of tool: EditorTool) -> Double {
        switch tool {
        case .auto: recipe.auto == nil ? 0 : recipe.autoIntensity
        case .adjustment(let adjustment): recipe[adjustment]
        }
    }

    func setValue(_ value: Double, for tool: EditorTool) {
        switch tool {
        case .auto:
            if recipe.auto == nil { toggleAuto() }
            recipe.autoIntensity = min(max(value, 0), 1)
        case .adjustment(let adjustment):
            recipe[adjustment] = value
        }
    }

    /// Auto on (asks Core Image once, then keeps its answer in the recipe) or off.
    func toggleAuto() {
        if recipe.auto != nil {
            recipe.auto = nil
            recipe.autoIntensity = 1
            return
        }
        guard let original, !isComputingAuto else { return }
        isComputingAuto = true
        Task {
            let auto = await Self.computeAuto(original)
            isComputingAuto = false
            recipe.auto = auto
            recipe.autoIntensity = 1
        }
    }

    func selectFilter(_ filter: EditFilter) {
        if recipe.filter != filter { recipe.filterIntensity = 1 }
        recipe.filter = filter
    }

    // MARK: Crop

    var hasGeometryChanges: Bool { recipe.hasGeometryChanges || recipe.cropAspect != .freeform }

    func rotateLeft() {
        // Flip is applied after the rotation, so on a mirrored image the turn goes the other way.
        recipe.quarterTurns = (recipe.quarterTurns + (recipe.isFlipped ? 3 : 1)) % 4
        if let crop = recipe.crop { recipe.crop = EditGeometry.rotatedLeft(crop) }
        if recipe.cropAspect.hasOrientation { recipe.cropPortrait.toggle() }
    }

    func flip() {
        recipe.isFlipped.toggle()
        if let crop = recipe.crop { recipe.crop = EditGeometry.flipped(crop) }
    }

    func setAspect(_ aspect: CropAspect, portrait: Bool? = nil) {
        recipe.cropAspect = aspect
        if let portrait { recipe.cropPortrait = portrait }
        guard let ratio = cropUnitRatio else { return }
        let current = recipe.crop ?? .full
        // Photos keeps as much of the current crop as the new shape allows.
        recipe.crop = EditGeometry.fit(unitRatio: ratio, in: current)
    }

    func resetGeometry() {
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

    /// Revert to Original: forgets the stored recipe.
    func revertToOriginal() {
        recipe = EditRecipe()
        store.revert(item)
    }

    // MARK: Rendering

    var displayedImage: CGImage? {
        showsOriginal ? original : (preview ?? original)
    }

    private func scheduleRender() {
        needsRender = true
        guard renderTask == nil, original != nil else { return }
        renderTask = Task {
            while needsRender, let original {
                needsRender = false
                let recipe = recipe
                let canvas = mode == .crop
                let image = await Self.render(original, recipe: recipe, includeCrop: !canvas)
                if let image {
                    preview = image
                    previewIsCanvas = canvas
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

    @concurrent
    private static func render(_ image: CGImage, recipe: EditRecipe, includeCrop: Bool) async -> CGImage? {
        EditRenderer.render(image, recipe: recipe, includeCrop: includeCrop)
    }

    @concurrent
    private static func computeAuto(_ image: CGImage) async -> AutoEnhancement {
        EditRenderer.autoEnhancement(for: image)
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
