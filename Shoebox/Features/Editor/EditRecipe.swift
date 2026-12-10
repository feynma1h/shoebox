import CoreGraphics
import CryptoKit
import Foundation

// The description of a non-destructive edit. A recipe is stored per item in the
// app's own Application Support directory (see `EditStore`) and applied by
// `EditRenderer` whenever the item is shown; the file on the drive never changes.

/// One slider of the Adjust tool, in the order Photos lists them.
nonisolated enum EditAdjustment: String, Codable, CaseIterable, Sendable, Identifiable, CodingKeyRepresentable {
    case exposure
    case brilliance
    case highlights
    case shadows
    case contrast
    case brightness
    case blackPoint
    case saturation
    case vibrance
    case warmth
    case tint
    case sharpness
    case definition
    case noiseReduction
    case vignette
    // Added for the Mac's grouped Adjust sidebar. Stored like the others (absent at 0), so
    // recipes saved before them decode and fingerprint exactly as before.
    /// The Light group's summary slider: moves Exposure, Brightness, Shadows and Highlights together.
    case light
    /// The Color group's summary slider: moves Saturation and Vibrance together.
    case color
    /// Black & White: how far the picture turns to black and white (its summary slider).
    case blackAndWhite
    /// Black & White: which colours come out lighter (positive: warm ones, negative: cool ones).
    case blackAndWhiteNeutrals
    /// Black & White: the contrast of the black-and-white picture.
    case blackAndWhiteTone
    /// Black & White: film grain.
    case blackAndWhiteGrain
    /// Vignette: how far in it reaches (negative: tighter, positive: wider).
    case vignetteRadius
    /// Vignette: how gradually it fades in.
    case vignetteSoftness

    var id: String { rawValue }

    /// The sliders of the Adjust dial on iPhone and iPad, in Photos' order. The rest are
    /// the Mac sidebar's (any recipe still renders them all).
    static let dial: [EditAdjustment] = [
        .exposure, .brilliance, .highlights, .shadows, .contrast, .brightness, .blackPoint,
        .saturation, .vibrance, .warmth, .tint, .sharpness, .definition, .noiseReduction, .vignette,
    ]

    var title: String {
        switch self {
        case .exposure: "Exposure"
        case .brilliance: "Brilliance"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .contrast: "Contrast"
        case .brightness: "Brightness"
        case .blackPoint: "Black Point"
        case .saturation: "Saturation"
        case .vibrance: "Vibrance"
        case .warmth: "Warmth"
        case .tint: "Tint"
        case .sharpness: "Sharpness"
        case .definition: "Definition"
        case .noiseReduction: "Noise Reduction"
        case .vignette: "Vignette"
        case .light: "Light"
        case .color: "Color"
        case .blackAndWhite: "Intensity"
        case .blackAndWhiteNeutrals: "Neutrals"
        case .blackAndWhiteTone: "Tone"
        case .blackAndWhiteGrain: "Grain"
        case .vignetteRadius: "Radius"
        case .vignetteSoftness: "Softness"
        }
    }

    var symbol: String {
        switch self {
        case .exposure: "plusminus.circle"
        case .brilliance: "sun.lefthalf.filled"
        case .highlights: "circle.lefthalf.filled.righthalf.striped.horizontal"
        case .shadows: "circle.lefthalf.striped.horizontal"
        case .contrast: "circle.lefthalf.filled"
        case .brightness: "sun.max.fill"
        case .blackPoint: "circle.fill"
        case .saturation: "drop.halffull"
        case .vibrance: "triangle.lefthalf.filled"
        case .warmth: "thermometer.medium"
        case .tint: "eyedropper.halffull"
        case .sharpness: "righttriangle.fill"
        case .definition: "triangle.fill"
        case .noiseReduction: "aqi.medium"
        case .vignette: "circle.dashed.inset.filled"
        case .light: "sun.max"
        case .color: "paintpalette"
        case .blackAndWhite: "circle.righthalf.filled"
        case .blackAndWhiteNeutrals: "circle.lefthalf.filled"
        case .blackAndWhiteTone: "circle.lefthalf.filled.inverse"
        case .blackAndWhiteGrain: "circle.dotted"
        case .vignetteRadius: "circle.dashed"
        case .vignetteSoftness: "circle.dotted.circle"
        }
    }

    /// Values are stored in these units; the UI shows them × 100, like Photos.
    var range: ClosedRange<Double> {
        switch self {
        case .sharpness, .definition, .noiseReduction, .blackAndWhite, .blackAndWhiteGrain: 0...1
        default: -1...1
        }
    }

    /// The groups of the Mac's Adjust sidebar, in Photos for Mac's order: each has a summary
    /// slider (or none), an Auto button where one makes sense, and its own sliders under Options.
    nonisolated enum Group: String, CaseIterable, Identifiable, Sendable {
        case light
        case color
        case blackAndWhite
        case whiteBalance
        case definition
        case noiseReduction
        case sharpen
        case vignette

        var id: String { rawValue }

        var title: String {
            switch self {
            case .light: "Light"
            case .color: "Color"
            case .blackAndWhite: "Black & White"
            case .whiteBalance: "White Balance"
            case .definition: "Definition"
            case .noiseReduction: "Noise Reduction"
            case .sharpen: "Sharpen"
            case .vignette: "Vignette"
            }
        }

        /// The group's symbol. Photos draws its own artwork for these; these SF Symbols are the
        /// nearest public ones (the dial's symbols for the same sliders where there is one).
        var symbol: String {
            switch self {
            case .light: "sun.max"
            case .color: "paintpalette"
            case .blackAndWhite: "circle.righthalf.filled"
            case .whiteBalance: "thermometer.medium"
            case .definition: EditAdjustment.definition.symbol
            case .noiseReduction: EditAdjustment.noiseReduction.symbol
            case .sharpen: EditAdjustment.sharpness.symbol
            case .vignette: EditAdjustment.vignette.symbol
            }
        }

        /// The slider under the group's name; nil when the group shows its sliders directly.
        var summary: EditAdjustment? {
            switch self {
            case .light: .light
            case .color: .color
            case .blackAndWhite: .blackAndWhite
            case .whiteBalance: nil
            case .definition: .definition
            case .noiseReduction: .noiseReduction
            case .sharpen: .sharpness
            case .vignette: .vignette
            }
        }

        /// The group's own sliders: under Options, or (without a summary) shown directly.
        var options: [EditAdjustment] {
            switch self {
            case .light: [.brilliance, .exposure, .highlights, .shadows, .brightness, .contrast, .blackPoint]
            case .color: [.saturation, .vibrance]
            case .blackAndWhite: [.blackAndWhiteNeutrals, .blackAndWhiteTone, .blackAndWhiteGrain]
            case .whiteBalance: [.warmth, .tint]
            case .definition, .noiseReduction, .sharpen: []
            case .vignette: [.vignetteRadius, .vignetteSoftness]
            }
        }

        /// Every slider of the group.
        var adjustments: [EditAdjustment] { (summary.map { [$0] } ?? []) + options }

        /// The group has an Auto button: Light and Color from the photo's own tones and
        /// colours, White Balance from its average colour.
        var hasAuto: Bool { self == .light || self == .color || self == .whiteBalance }
    }
}

/// The looks of the Filters tool, named as in Photos (the effects are approximations).
nonisolated enum EditFilter: String, Codable, CaseIterable, Sendable, Identifiable {
    case original
    case vivid
    case vividWarm
    case vividCool
    case dramatic
    case dramaticWarm
    case dramaticCool
    case mono
    case silvertone
    case noir

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .vivid: "Vivid"
        case .vividWarm: "Vivid Warm"
        case .vividCool: "Vivid Cool"
        case .dramatic: "Dramatic"
        case .dramaticWarm: "Dramatic Warm"
        case .dramaticCool: "Dramatic Cool"
        case .mono: "Mono"
        case .silvertone: "Silvertone"
        case .noir: "Noir"
        }
    }
}

/// Aspect ratio presets of the Crop tool, in Photos' order. Ratios are given landscape
/// (≥ 1); `EditRecipe.cropPortrait` turns them upright.
nonisolated enum CropAspect: String, Codable, CaseIterable, Sendable, Identifiable {
    case original
    case freeform
    case square
    case wide16x9
    /// Stored under its earlier name, so recipes saved with it still load.
    case ratio5x4 = "ratio10x8"
    case ratio7x5
    case ratio4x3
    case ratio5x3
    case ratio3x2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .freeform: "Freeform"
        case .original: "Original"
        case .square: "Square"
        case .wide16x9: "16:9"
        case .ratio5x4: "5:4"
        case .ratio7x5: "7:5"
        case .ratio4x3: "4:3"
        case .ratio5x3: "5:3"
        case .ratio3x2: "3:2"
        }
    }

    /// Whether the portrait / landscape switch means anything for this preset.
    var hasOrientation: Bool { self != .freeform && self != .square && self != .original }

    /// Width ÷ height in pixels, or nil when the crop is unconstrained.
    func pixelRatio(canvas: CGSize, portrait: Bool) -> Double? {
        let landscape: Double
        switch self {
        case .freeform: return nil
        case .original:
            guard canvas.width > 0, canvas.height > 0 else { return nil }
            return canvas.width / canvas.height
        case .square: return 1
        case .wide16x9: landscape = 16.0 / 9
        case .ratio5x4: landscape = 5.0 / 4
        case .ratio7x5: landscape = 7.0 / 5
        case .ratio4x3: landscape = 4.0 / 3
        case .ratio5x3: landscape = 5.0 / 3
        case .ratio3x2: landscape = 3.0 / 2
        }
        return portrait ? 1 / landscape : landscape
    }
}

/// A rectangle in unit coordinates of the canvas (the rotated, flipped and
/// straightened image), origin at the top left.
nonisolated struct EditCropRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = EditCropRect(x: 0, y: 0, width: 1, height: 1)

    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    var isFull: Bool {
        abs(x) < 1e-4 && abs(y) < 1e-4 && abs(width - 1) < 1e-4 && abs(height - 1) < 1e-4
    }
}

/// Auto-enhance as Core Image proposed it for this photo, frozen so the same
/// recipe always renders the same way (at any size, on any launch).
nonisolated struct AutoEnhancement: Codable, Hashable, Sendable {
    nonisolated struct Step: Codable, Hashable, Sendable {
        var filter: String
        /// Numbers are stored as one-element arrays, vectors as their components.
        var parameters: [String: [Double]]
    }

    var steps: [Step]
}

/// The part of a video that plays, in seconds of the file. Videos are only trimmed
/// (colour, filters and crop are photo-only for now).
nonisolated struct VideoTrim: Codable, Hashable, Sendable {
    var start: Double
    var end: Double

    /// The shortest trim the handles allow (shorter clips keep their whole length).
    static let minimumLength = 0.5

    init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    /// The whole of a clip of `duration` seconds.
    static func full(_ duration: Double) -> VideoTrim {
        VideoTrim(start: 0, end: max(duration, 0))
    }

    var length: Double { max(end - start, 0) }

    /// Kept inside 0...duration, start before end, at least `minimumLength` long
    /// (or the whole clip when it is shorter than that).
    func clamped(toDuration duration: Double) -> VideoTrim {
        let duration = max(duration, 0)
        let minimum = min(Self.minimumLength, duration)
        let start = min(max(self.start.isFinite ? self.start : 0, 0), duration - minimum)
        let end = min(max(self.end.isFinite ? self.end : duration, start + minimum), duration)
        return VideoTrim(start: start, end: end)
    }

    /// Whether this trim keeps (practically) the whole clip.
    func isFull(duration: Double) -> Bool {
        start < 0.01 && end > duration - 0.01
    }
}

nonisolated struct EditRecipe: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion

    /// nil = Auto never applied.
    var auto: AutoEnhancement?
    var autoIntensity: Double = 1
    /// Auto switched off with a tap on its button; `auto` and its strength are kept.
    var autoDisabled = false

    /// Slider values; an adjustment at 0 is absent.
    var adjustments: [EditAdjustment: Double] = [:]
    /// Adjustments switched off with a tap on their button (Photos keeps the value):
    /// rendered as if at 0 until switched back on.
    var disabledAdjustments: Set<EditAdjustment> = []

    var filter: EditFilter = .original
    var filterIntensity: Double = 1

    /// Counter-clockwise quarter turns, 0...3, applied first.
    var quarterTurns = 0
    /// Quarter turns in a whole turn.
    static let quarterTurnsPerTurn = 4
    /// Mirrored left to right after the rotation (so "flip" is always horizontal on screen).
    var isFlipped = false
    /// Degrees, positive = clockwise, -45...45. The image is scaled up to keep the frame filled.
    var straighten: Double = 0
    /// How far straighten turns the picture either way (degrees).
    static let straightenRange: ClosedRange<Double> = -45...45
    /// nil = the whole canvas.
    var crop: EditCropRect?
    /// Remembered so the Crop tool reopens with the same constraint.
    var cropAspect: CropAspect = .freeform
    var cropPortrait = false

    /// Videos: the part that plays; nil = all of it.
    var trim: VideoTrim?
    /// Videos: the sound is removed (Photos' mute button in the editor).
    var isMuted = false

    init() {}

    /// The stored value of a slider, whether or not it is switched off.
    subscript(_ adjustment: EditAdjustment) -> Double {
        get { adjustments[adjustment] ?? 0 }
        set {
            let clamped = min(max(newValue, adjustment.range.lowerBound), adjustment.range.upperBound)
            adjustments[adjustment] = abs(clamped) < 0.0005 ? nil : clamped
            if adjustments[adjustment] == nil { disabledAdjustments.remove(adjustment) }
        }
    }

    func isEnabled(_ adjustment: EditAdjustment) -> Bool {
        !disabledAdjustments.contains(adjustment)
    }

    /// The value the renderer applies: 0 while the adjustment is switched off.
    func effective(_ adjustment: EditAdjustment) -> Double {
        isEnabled(adjustment) ? self[adjustment] : 0
    }

    /// The value the renderer uses: `effective(_:)` plus what the Light and Color summary
    /// sliders add to the sliders they move, kept inside the slider's range.
    func resolved(_ adjustment: EditAdjustment) -> Double {
        let light = effective(.light), color = effective(.color)
        let added: Double = switch adjustment {
        case .exposure: light * 0.35
        case .brightness: light * 0.25
        // Brightening lifts the shadows; darkening holds back the highlights.
        case .shadows: max(light, 0) * 0.3
        case .highlights: min(light, 0) * 0.4
        case .saturation: color * 0.5
        case .vibrance: color * 0.5
        default: 0
        }
        return min(max(effective(adjustment) + added, adjustment.range.lowerBound), adjustment.range.upperBound)
    }

    /// Switches a set adjustment off (value kept) or back on. An adjustment at 0 has
    /// nothing to switch.
    mutating func toggleEnabled(_ adjustment: EditAdjustment) {
        if disabledAdjustments.contains(adjustment) {
            disabledAdjustments.remove(adjustment)
        } else if adjustments[adjustment] != nil {
            disabledAdjustments.insert(adjustment)
        }
    }

    /// Auto is applied and switched on.
    var isAutoActive: Bool { auto != nil && !autoDisabled && autoIntensity > 0.001 }

    var hasColorChanges: Bool {
        isAutoActive
            || adjustments.contains { isEnabled($0.key) && abs($0.value) >= 0.0005 }
            || (filter != .original && filterIntensity > 0.001)
    }

    var hasGeometryChanges: Bool {
        quarterTurns % Self.quarterTurnsPerTurn != 0 || isFlipped || abs(straighten) >= 0.01 || !(crop?.isFull ?? true)
    }

    /// Nothing to apply: the photo looks exactly like its file.
    var isIdentity: Bool { !hasColorChanges && !hasGeometryChanges }

    /// Nothing worth keeping: no value is set, even a switched-off one, and no trim.
    /// (A recipe whose only adjustments are switched off still renders as the original,
    /// but is kept, as Photos keeps it, so they can be switched back on.)
    var isEmpty: Bool {
        !hasGeometryChanges && auto == nil && adjustments.isEmpty
            && (filter == .original || filterIntensity <= 0.001) && trim == nil && !isMuted
    }

    /// Recipe with the crop rectangle removed (the Crop tool shows the whole canvas).
    var withoutCrop: EditRecipe {
        var copy = self
        copy.crop = nil
        return copy
    }

    /// Short, stable fingerprint, used in thumbnail cache keys.
    var digest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // Lenient decoding: fields added later default instead of failing the whole recipe.
    private enum CodingKeys: String, CodingKey {
        case version, auto, autoIntensity, adjustments, filter, filterIntensity
        case quarterTurns, isFlipped, straighten, crop, cropAspect, cropPortrait
        case autoDisabled, disabledAdjustments, trim
        case isMuted = "muted"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        auto = try c.decodeIfPresent(AutoEnhancement.self, forKey: .auto)
        autoIntensity = try c.decodeIfPresent(Double.self, forKey: .autoIntensity) ?? 1
        // By name, skipping names this version doesn't know (from a later one).
        let values = (try? c.decodeIfPresent([String: Double].self, forKey: .adjustments)) ?? [:]
        adjustments = Dictionary(uniqueKeysWithValues: values.compactMap { name, value in
            EditAdjustment(rawValue: name).map { ($0, value) }
        })
        filter = (try? c.decodeIfPresent(EditFilter.self, forKey: .filter)) ?? .original
        filterIntensity = try c.decodeIfPresent(Double.self, forKey: .filterIntensity) ?? 1
        quarterTurns = try c.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? 0
        isFlipped = try c.decodeIfPresent(Bool.self, forKey: .isFlipped) ?? false
        straighten = try c.decodeIfPresent(Double.self, forKey: .straighten) ?? 0
        crop = try c.decodeIfPresent(EditCropRect.self, forKey: .crop)
        cropAspect = (try? c.decodeIfPresent(CropAspect.self, forKey: .cropAspect)) ?? .freeform
        cropPortrait = try c.decodeIfPresent(Bool.self, forKey: .cropPortrait) ?? false
        autoDisabled = (try? c.decodeIfPresent(Bool.self, forKey: .autoDisabled)) ?? false
        // Unknown names (from a later version) are skipped rather than failing the recipe.
        let off = (try? c.decodeIfPresent([String].self, forKey: .disabledAdjustments)) ?? []
        disabledAdjustments = Set(off.compactMap(EditAdjustment.init(rawValue:)))
        trim = try? c.decodeIfPresent(VideoTrim.self, forKey: .trim)
        isMuted = (try? c.decodeIfPresent(Bool.self, forKey: .isMuted)) ?? false
    }

    /// Fields added after the first version are only written when set, so recipes
    /// without them encode (and fingerprint) exactly as before.
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(auto, forKey: .auto)
        try c.encode(autoIntensity, forKey: .autoIntensity)
        try c.encode(adjustments, forKey: .adjustments)
        try c.encode(filter, forKey: .filter)
        try c.encode(filterIntensity, forKey: .filterIntensity)
        try c.encode(quarterTurns, forKey: .quarterTurns)
        try c.encode(isFlipped, forKey: .isFlipped)
        try c.encode(straighten, forKey: .straighten)
        try c.encodeIfPresent(crop, forKey: .crop)
        try c.encode(cropAspect, forKey: .cropAspect)
        try c.encode(cropPortrait, forKey: .cropPortrait)
        if autoDisabled { try c.encode(true, forKey: .autoDisabled) }
        if !disabledAdjustments.isEmpty {
            // Sorted, so the same recipe always has the same fingerprint.
            try c.encode(disabledAdjustments.map(\.rawValue).sorted(), forKey: .disabledAdjustments)
        }
        try c.encodeIfPresent(trim, forKey: .trim)
        if isMuted { try c.encode(true, forKey: .isMuted) }
    }
}

// MARK: - Geometry

/// Pure geometry of the Crop tool. No UI, no isolation: unit-tested.
nonisolated enum EditGeometry {
    /// Size of the image after the quarter turns (flip and straighten keep it).
    static func canvasSize(source: CGSize, recipe: EditRecipe) -> CGSize {
        recipe.quarterTurns % 2 == 0 ? source : CGSize(width: source.height, height: source.width)
    }

    /// How much a straightened image is enlarged so that it still covers its whole frame.
    static func straightenScale(canvas: CGSize, degrees: Double) -> Double {
        guard canvas.width > 0, canvas.height > 0, degrees != 0 else { return 1 }
        let angle = abs(degrees) * .pi / 180
        let ratio = max(canvas.width / canvas.height, canvas.height / canvas.width)
        return cos(angle) + ratio * sin(angle)
    }

    /// Pixel size of the edited image for a source of `source` pixels.
    static func outputSize(source: CGSize, recipe: EditRecipe) -> CGSize {
        let canvas = canvasSize(source: source, recipe: recipe)
        let crop = recipe.crop ?? .full
        return CGSize(width: max(1, (canvas.width * crop.width).rounded()),
                      height: max(1, (canvas.height * crop.height).rounded()))
    }

    /// Width ÷ height of a unit-space rectangle whose pixel ratio is `pixelRatio`.
    static func unitRatio(pixelRatio: Double, canvas: CGSize) -> Double {
        guard canvas.width > 0, canvas.height > 0 else { return pixelRatio }
        return pixelRatio * canvas.height / canvas.width
    }

    /// The largest rectangle of `unitRatio` that fits in `rect`, centred on it.
    static func fit(unitRatio ratio: Double, in rect: EditCropRect) -> EditCropRect {
        guard ratio > 0, rect.width > 0, rect.height > 0 else { return rect }
        var width = rect.width, height = width / ratio
        if height > rect.height {
            height = rect.height
            width = height * ratio
        }
        return EditCropRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// Crop rectangle after one counter-clockwise quarter turn of the canvas.
    static func rotatedLeft(_ rect: EditCropRect) -> EditCropRect {
        EditCropRect(x: rect.y, y: 1 - rect.x - rect.width, width: rect.height, height: rect.width)
    }

    /// Crop rectangle after mirroring the canvas left to right.
    static func flipped(_ rect: EditCropRect) -> EditCropRect {
        EditCropRect(x: 1 - rect.x - rect.width, y: rect.y, width: rect.width, height: rect.height)
    }

    nonisolated enum Handle: Hashable, Sendable, CaseIterable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
        case top, bottom, leading, trailing
        case move

        var movesLeft: Bool { self == .topLeading || self == .bottomLeading || self == .leading }
        var movesRight: Bool { self == .topTrailing || self == .bottomTrailing || self == .trailing }
        var movesTop: Bool { self == .topLeading || self == .topTrailing || self == .top }
        var movesBottom: Bool { self == .bottomLeading || self == .bottomTrailing || self == .bottom }
        var isCorner: Bool { (movesLeft || movesRight) && (movesTop || movesBottom) }
    }

    /// Drags `handle` of `start` by `translation` (unit coordinates), keeping the
    /// rectangle inside the canvas, at least `minimum` wide and high, and, when
    /// `unitRatio` is given, at that aspect ratio with the opposite side anchored.
    static func drag(_ start: EditCropRect, handle: Handle, by translation: CGSize,
                     unitRatio ratio: Double?, minimum: Double = 0.06) -> EditCropRect {
        let dx = translation.width, dy = translation.height
        if handle == .move {
            let x = min(max(start.x + dx, 0), 1 - start.width)
            let y = min(max(start.y + dy, 0), 1 - start.height)
            return EditCropRect(x: x, y: y, width: start.width, height: start.height)
        }
        var left = start.minX, right = start.maxX, top = start.minY, bottom = start.maxY
        if handle.movesLeft { left = min(max(left + dx, 0), right - minimum) }
        if handle.movesRight { right = max(min(right + dx, 1), left + minimum) }
        if handle.movesTop { top = min(max(top + dy, 0), bottom - minimum) }
        if handle.movesBottom { bottom = max(min(bottom + dy, 1), top + minimum) }
        guard let ratio, ratio > 0 else {
            return EditCropRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        var width = right - left, height = bottom - top
        if handle.isCorner {
            // Follow whichever side moved more, relative to the rectangle's shape.
            if abs(dx) / max(start.width, 1e-6) >= abs(dy) / max(start.height, 1e-6) {
                height = width / ratio
            } else {
                width = height * ratio
            }
            let anchorX = handle.movesLeft ? start.maxX : start.minX
            let anchorY = handle.movesTop ? start.maxY : start.minY
            let maxWidth = handle.movesLeft ? anchorX : 1 - anchorX
            let maxHeight = handle.movesTop ? anchorY : 1 - anchorY
            let scale = min(1, maxWidth / width, maxHeight / height)
            width *= scale
            height *= scale
            if width < minimum || height < minimum {
                let grow = max(minimum / max(width, 1e-6), minimum / max(height, 1e-6))
                width *= grow
                height *= grow
            }
            return EditCropRect(x: handle.movesLeft ? anchorX - width : anchorX,
                                y: handle.movesTop ? anchorY - height : anchorY,
                                width: width, height: height)
        }
        // Edge: the other dimension follows, centred on the rectangle's middle.
        if handle.movesLeft || handle.movesRight {
            height = width / ratio
            let maxHeight = 2 * min(start.midY, 1 - start.midY)
            if height > maxHeight {
                height = maxHeight
                width = height * ratio
            }
            let x = handle.movesLeft ? right - width : left
            return EditCropRect(x: x, y: start.midY - height / 2, width: width, height: height)
        } else {
            width = height * ratio
            let maxWidth = 2 * min(start.midX, 1 - start.midX)
            if width > maxWidth {
                width = maxWidth
                height = width / ratio
            }
            let y = handle.movesTop ? bottom - height : top
            return EditCropRect(x: start.midX - width / 2, y: y, width: width, height: height)
        }
    }
}
