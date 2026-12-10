import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Applies an `EditRecipe` with Core Image. Everything here is synchronous and
/// nonisolated: call it from a background queue or a `@concurrent` function,
/// never from the main actor at full resolution.
///
/// Order: auto-enhance → filter → light → colour → black & white → detail → vignette → geometry
/// (quarter turns, flip, straighten, crop). Radii scale with the image so a
/// thumbnail and the full-size picture look alike.
nonisolated enum EditRenderer {
    /// One GPU context for the whole app; CIContext is thread-safe.
    static let context = CIContext(options: [.cacheIntermediates: false, .name: "Shoebox.Edit"])

    // MARK: Whole recipe

    /// `image` must already have its EXIF orientation applied. An identity recipe returns it unchanged.
    static func apply(_ recipe: EditRecipe, to image: CIImage, includeCrop: Bool = true) -> CIImage {
        guard !recipe.isIdentity else { return image }
        return applyGeometry(recipe, to: applyColor(recipe, to: image), includeCrop: includeCrop)
    }

    /// Renders `image` (oriented) with `recipe` into a new bitmap in the image's own colour space.
    static func render(_ image: CGImage, recipe: EditRecipe, includeCrop: Bool = true) -> CGImage? {
        guard !recipe.isIdentity else { return image }
        let output = apply(recipe, to: CIImage(cgImage: image), includeCrop: includeCrop)
        return makeCGImage(output, colorSpace: image.colorSpace, deep: image.bitsPerComponent > 8)
    }

    static func makeCGImage(_ image: CIImage, colorSpace: CGColorSpace?, deep: Bool = false) -> CGImage? {
        let extent = image.extent.integral
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else { return nil }
        let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(image, from: extent, format: deep ? .RGBAh : .RGBA8, colorSpace: space)
    }

    // MARK: Colour

    static func applyColor(_ recipe: EditRecipe, to input: CIImage) -> CIImage {
        guard recipe.hasColorChanges else { return input }
        let extent = input.extent
        let longSide = max(extent.width, extent.height)
        var image = input

        if let auto = recipe.auto, recipe.isAutoActive {
            image = blend(image, applying(auto, to: image), amount: recipe.autoIntensity)
        }
        if recipe.filter != .original, recipe.filterIntensity > 0.001 {
            image = blend(image, applying(recipe.filter, to: image, longSide: longSide), amount: recipe.filterIntensity)
        }
        image = applyLight(recipe, to: image, longSide: longSide)
        image = applyColorAdjustments(recipe, to: image)
        image = applyBlackAndWhite(recipe, to: image, longSide: longSide)
        image = applyDetail(recipe, to: image, longSide: longSide)

        let vignette = recipe.effective(.vignette)
        if abs(vignette) > 0.001 {
            // Radius and Softness move the defaults (0.42 of the diagonal, falloff 0.6) either way.
            let radius = 0.42 + recipe.effective(.vignetteRadius) * 0.25
            let falloff = min(max(0.6 + recipe.effective(.vignetteSoftness) * 0.38, 0.05), 1)
            let filter = CIFilter.vignetteEffect()
            filter.inputImage = image
            filter.center = CGPoint(x: extent.midX, y: extent.midY)
            filter.radius = Float(hypot(extent.width, extent.height) * radius)
            filter.intensity = Float(vignette)
            filter.falloff = Float(falloff)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: extent)
    }

    /// Black & White: a mix of the channels (Neutrals weighs warm against cool colours), its
    /// own contrast (Tone) and film grain, faded in by Intensity.
    private static func applyBlackAndWhite(_ recipe: EditRecipe, to input: CIImage, longSide: CGFloat) -> CIImage {
        let intensity = recipe.effective(.blackAndWhite)
        guard intensity > 0.001 else { return input }
        let neutrals = recipe.effective(.blackAndWhiteNeutrals)
        // Rec. 709 luma, shifted towards red (positive) or blue (negative), still summing to 1.
        let red = 0.2126 + neutrals * 0.25, blue = 0.0722 - neutrals * 0.06
        let green = 1 - red - blue
        let weights = CIVector(x: red, y: green, z: blue, w: 0)
        let mix = CIFilter.colorMatrix()
        mix.inputImage = input
        mix.rVector = weights
        mix.gVector = weights
        mix.bVector = weights
        mix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        var mono = mix.outputImage ?? input

        let tone = recipe.effective(.blackAndWhiteTone)
        if abs(tone) > 0.001 {
            let curves = CIFilter.colorCurves()
            curves.inputImage = mono
            curves.curvesData = LightCurve(contrast: tone, brightness: 0, blackPoint: 0, highlightLift: 0).tableData()
            curves.curvesDomain = CIVector(x: 0, y: 1)
            curves.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            mono = curves.outputImage ?? mono
        }

        let grain = recipe.effective(.blackAndWhiteGrain)
        if grain > 0.001, let noise = CIFilter.randomGenerator().outputImage {
            // Grey noise around zero, its grains a fixed share of the picture so a thumbnail
            // and the full-size photo look alike.
            let size = max(1, longSide / 1500)
            let amount = grain * 0.2
            let grey = CIFilter.colorMatrix()
            grey.inputImage = noise.transformed(by: CGAffineTransform(scaleX: size, y: size))
            let channel = CIVector(x: amount, y: 0, z: 0, w: 0)
            grey.rVector = channel
            grey.gVector = channel
            grey.bVector = channel
            grey.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            grey.biasVector = CIVector(x: -amount / 2, y: -amount / 2, z: -amount / 2, w: 0)
            let add = CIFilter.additionCompositing()
            add.inputImage = grey.outputImage?.cropped(to: input.extent)
            add.backgroundImage = mono
            mono = add.outputImage ?? mono
        }
        return blend(input, mono.cropped(to: input.extent), amount: intensity)
    }

    /// Exposure, Brilliance, Highlights, Shadows, Contrast, Brightness, Black Point (and Light,
    /// through `resolved(_:)`).
    private static func applyLight(_ recipe: EditRecipe, to input: CIImage, longSide: CGFloat) -> CIImage {
        var image = input
        let exposure = recipe.resolved(.exposure)
        if abs(exposure) > 0.001 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(exposure * 1.6)
            image = filter.outputImage ?? image
        }

        // Brilliance (approximate): lift shadows, hold back highlights, flatten contrast a little.
        let brilliance = recipe.effective(.brilliance)
        let highlights = recipe.resolved(.highlights)
        let shadowAmount = min(max(recipe.resolved(.shadows) * 0.9 + brilliance * 0.35, -1), 1)
        var highlightAmount = 1.0
        if highlights < 0 { highlightAmount += highlights * 0.9 }
        if brilliance > 0 { highlightAmount -= brilliance * 0.3 }
        highlightAmount = min(max(highlightAmount, 0), 1)
        if abs(shadowAmount) > 0.001 || highlightAmount < 0.999 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.shadowAmount = Float(shadowAmount)
            filter.highlightAmount = Float(highlightAmount)
            filter.radius = Float(max(1, longSide * 0.006))
            image = filter.outputImage ?? image
        }

        let curve = LightCurve(
            contrast: recipe.effective(.contrast) - brilliance * 0.15,
            brightness: recipe.resolved(.brightness) + brilliance * 0.1,
            blackPoint: recipe.effective(.blackPoint),
            highlightLift: max(highlights, 0)
        )
        if !curve.isIdentity {
            let filter = CIFilter.colorCurves()
            filter.inputImage = image
            filter.curvesData = curve.tableData()
            filter.curvesDomain = CIVector(x: 0, y: 1)
            filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            image = filter.outputImage ?? image
        }
        return image
    }

    /// Saturation, Vibrance (and Color, through `resolved(_:)`), Warmth, Tint.
    private static func applyColorAdjustments(_ recipe: EditRecipe, to input: CIImage) -> CIImage {
        var image = input
        let saturation = recipe.resolved(.saturation)
        if abs(saturation) > 0.001 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.saturation = Float(1 + saturation)
            image = filter.outputImage ?? image
        }
        let vibrance = recipe.resolved(.vibrance)
        if abs(vibrance) > 0.001 {
            let filter = CIFilter.vibrance()
            filter.inputImage = image
            filter.amount = Float(vibrance)
            image = filter.outputImage ?? image
        }
        let warmth = recipe.effective(.warmth), tint = recipe.effective(.tint)
        if abs(warmth) > 0.001 || abs(tint) > 0.001 {
            image = temperature(image, warmth: warmth, tint: tint)
        }
        return image
    }

    /// Sharpness, Definition (approximate: large-radius unsharp mask), Noise Reduction.
    private static func applyDetail(_ recipe: EditRecipe, to input: CIImage, longSide: CGFloat) -> CIImage {
        var image = input
        let noise = recipe.effective(.noiseReduction)
        if noise > 0.001 {
            let filter = CIFilter.noiseReduction()
            filter.inputImage = image
            filter.noiseLevel = Float(0.005 + noise * 0.035)
            filter.sharpness = 0.2
            image = filter.outputImage ?? image
        }
        let definition = recipe.effective(.definition)
        if definition > 0.001 {
            let filter = CIFilter.unsharpMask()
            filter.inputImage = image
            filter.radius = Float(max(2, longSide * 0.012))
            filter.intensity = Float(definition * 0.6)
            image = filter.outputImage ?? image
        }
        let sharpness = recipe.effective(.sharpness)
        if sharpness > 0.001 {
            let filter = CIFilter.sharpenLuminance()
            filter.inputImage = image
            filter.sharpness = Float(sharpness * 1.2)
            filter.radius = Float(min(2.5, max(0.8, longSide / 2000 * 1.5)))
            image = filter.outputImage ?? image
        }
        return image
    }

    /// Warm = more orange, positive tint = more magenta (as in Photos).
    static func temperature(_ image: CIImage, warmth: Double, tint: Double) -> CIImage {
        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = image
        filter.neutral = CIVector(x: 6500, y: 0)
        filter.targetNeutral = CIVector(x: 6500 - warmth * 2500, y: -tint * 60)
        return filter.outputImage ?? image
    }

    /// Cross-fades from `base` to `edited`: Auto and filter strength.
    private static func blend(_ base: CIImage, _ edited: CIImage, amount: Double) -> CIImage {
        guard amount < 0.999 else { return edited }
        let filter = CIFilter.dissolveTransition()
        filter.inputImage = base
        filter.targetImage = edited
        filter.time = Float(max(amount, 0))
        return filter.outputImage?.cropped(to: base.extent) ?? edited
    }

    // MARK: Auto

    /// Asks Core Image what Auto would do to `image` and freezes its answer.
    static func autoEnhancement(for image: CGImage) -> AutoEnhancement {
        let filters = CIImage(cgImage: image).autoAdjustmentFilters(options: [.redEye: false])
        let steps = filters.map { filter in
            var parameters: [String: [Double]] = [:]
            for key in filter.inputKeys where key != kCIInputImageKey {
                switch filter.value(forKey: key) {
                case let vector as CIVector:
                    parameters[key] = (0..<vector.count).map { Double(vector.value(at: $0)) }
                case let number as NSNumber:
                    parameters[key] = [number.doubleValue]
                default:
                    break
                }
            }
            return AutoEnhancement.Step(filter: filter.name, parameters: parameters)
        }
        return AutoEnhancement(steps: steps)
    }

    /// Averages of a photo, for the Mac's Auto buttons of Light, Color and White Balance.
    struct Statistics: Equatable {
        /// Mean of each channel, gamma-encoded sRGB, 0…1.
        var red: Double
        var green: Double
        var blue: Double
        /// Mean Rec. 709 luma of the gamma-encoded values.
        var luminance: Double
        /// Mean HSV saturation.
        var saturation: Double
    }

    /// Measures `image` from a small copy (the averages hardly change with size).
    static func statistics(of image: CGImage) -> Statistics? {
        let longSide = 64
        let scale = min(1, Double(longSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0, saturation = 0.0
        for index in stride(from: 0, to: data.count, by: 4) {
            let r = Double(data[index]) / 255, g = Double(data[index + 1]) / 255, b = Double(data[index + 2]) / 255
            red += r
            green += g
            blue += b
            let high = max(r, g, b), low = min(r, g, b)
            saturation += high > 0 ? (high - low) / high : 0
        }
        let count = Double(width * height)
        red /= count
        green /= count
        blue /= count
        return Statistics(red: red, green: green, blue: blue,
                          luminance: 0.2126 * red + 0.7152 * green + 0.0722 * blue, saturation: saturation / count)
    }

    /// What a group's Auto button sets, worked out from the photo's averages: Light brings the
    /// mean brightness towards mid-grey, Color the mean saturation towards a lively one, and
    /// White Balance makes the average colour grey (the "grey world" rule). Other groups have none.
    static func autoValues(for group: EditAdjustment.Group, statistics: Statistics) -> [EditAdjustment: Double] {
        func clamp(_ value: Double) -> Double { min(max(value, -1), 1) }
        switch group {
        case .light:
            return [.light: clamp((0.5 - statistics.luminance) * 2.5)]
        case .color:
            return [.color: clamp((0.45 - statistics.saturation) * 2)]
        case .whiteBalance:
            let mean = max((statistics.red + statistics.green + statistics.blue) / 3, 0.01)
            // Bluer than red → warm it up; greener than red and blue → towards magenta.
            return [.warmth: clamp((statistics.blue - statistics.red) / mean * 1.5),
                    .tint: clamp((statistics.green - (statistics.red + statistics.blue) / 2) / mean * 2)]
        default:
            return [:]
        }
    }

    private static func applying(_ auto: AutoEnhancement, to input: CIImage) -> CIImage {
        var image = input
        for step in auto.steps {
            guard let filter = CIFilter(name: step.filter) else { continue }
            filter.setValue(image, forKey: kCIInputImageKey)
            for (key, values) in step.parameters {
                let attributes = filter.attributes[key] as? [String: Any]
                if attributes?[kCIAttributeClass] as? String == "CIVector" {
                    filter.setValue(CIVector(values: values.map { CGFloat($0) }, count: values.count), forKey: key)
                } else if let value = values.first {
                    filter.setValue(NSNumber(value: value), forKey: key)
                }
            }
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    // MARK: Filters

    private static func applying(_ look: EditFilter, to input: CIImage, longSide: CGFloat) -> CIImage {
        switch look {
        case .original:
            return input
        case .vivid:
            return vivid(input)
        case .vividWarm:
            return temperature(vivid(input), warmth: 0.35, tint: 0)
        case .vividCool:
            return temperature(vivid(input), warmth: -0.35, tint: 0)
        case .dramatic:
            return dramatic(input, longSide: longSide)
        case .dramaticWarm:
            return temperature(dramatic(input, longSide: longSide), warmth: 0.4, tint: 0.05)
        case .dramaticCool:
            return temperature(dramatic(input, longSide: longSide), warmth: -0.4, tint: 0)
        case .mono:
            let filter = CIFilter.photoEffectMono()
            filter.inputImage = input
            return filter.outputImage ?? input
        case .silvertone:
            let tonal = CIFilter.photoEffectTonal()
            tonal.inputImage = input
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = tonal.outputImage ?? input
            exposure.ev = 0.25
            let curve = LightCurve(contrast: 0.25, brightness: 0, blackPoint: 0.1, highlightLift: 0)
            let curves = CIFilter.colorCurves()
            curves.inputImage = exposure.outputImage ?? input
            curves.curvesData = curve.tableData()
            curves.curvesDomain = CIVector(x: 0, y: 1)
            curves.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            return curves.outputImage ?? input
        case .noir:
            let filter = CIFilter.photoEffectNoir()
            filter.inputImage = input
            return filter.outputImage ?? input
        }
    }

    private static func vivid(_ input: CIImage) -> CIImage {
        let controls = CIFilter.colorControls()
        controls.inputImage = input
        controls.saturation = 1.22
        controls.contrast = 1.06
        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = controls.outputImage ?? input
        vibrance.amount = 0.3
        return vibrance.outputImage ?? input
    }

    private static func dramatic(_ input: CIImage, longSide: CGFloat) -> CIImage {
        let local = CIFilter.unsharpMask()
        local.inputImage = input
        local.radius = Float(max(2, longSide * 0.02))
        local.intensity = 0.55
        let tones = CIFilter.highlightShadowAdjust()
        tones.inputImage = local.outputImage ?? input
        tones.highlightAmount = 0.75
        tones.shadowAmount = 0.2
        tones.radius = Float(max(1, longSide * 0.006))
        let controls = CIFilter.colorControls()
        controls.inputImage = tones.outputImage ?? input
        controls.saturation = 0.72
        controls.contrast = 1.12
        controls.brightness = -0.03
        return (controls.outputImage ?? input).cropped(to: input.extent)
    }

    // MARK: Geometry

    static func applyGeometry(_ recipe: EditRecipe, to input: CIImage, includeCrop: Bool) -> CIImage {
        var image = input
        let turns = ((recipe.quarterTurns % 4) + 4) % 4
        if turns != 0 {
            // CGImagePropertyOrientation names how the stored pixels are turned; `.left`
            // (stored turned clockwise) is displayed by turning them counter-clockwise.
            let orientation: CGImagePropertyOrientation = [.up, .left, .down, .right][turns]
            image = image.oriented(orientation)
        }
        if recipe.isFlipped {
            image = image.oriented(.upMirrored)
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let canvas = image.extent

        if abs(recipe.straighten) >= 0.01 {
            let scale = EditGeometry.straightenScale(canvas: canvas.size, degrees: recipe.straighten)
            let radians = -recipe.straighten * .pi / 180 // Core Image turns counter-clockwise for positive angles
            let transform = CGAffineTransform(translationX: canvas.midX, y: canvas.midY)
                .rotated(by: radians)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -canvas.midX, y: -canvas.midY)
            // Clamping first keeps the frame's edges from fading into transparency.
            image = image.clampedToExtent().transformed(by: transform).cropped(to: canvas)
        }

        if includeCrop, let crop = recipe.crop, !crop.isFull {
            let rect = CGRect(
                x: canvas.width * crop.x,
                y: canvas.height * (1 - crop.y - crop.height),
                width: canvas.width * crop.width,
                height: canvas.height * crop.height
            ).integral.intersection(canvas)
            if rect.width >= 1, rect.height >= 1 {
                image = image.cropped(to: rect)
                    .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            }
        }
        return image
    }
}

/// The tone curve behind Contrast, Brightness, Black Point and positive Highlights,
/// sampled into a table for `CIColorCurves` (applied in sRGB, i.e. perceptually).
nonisolated struct LightCurve: Equatable {
    var contrast: Double
    var brightness: Double
    var blackPoint: Double
    var highlightLift: Double

    var isIdentity: Bool {
        abs(contrast) < 0.001 && abs(brightness) < 0.001 && abs(blackPoint) < 0.001 && abs(highlightLift) < 0.001
    }

    func value(at x: Double) -> Double {
        var y = x
        if blackPoint > 0 {
            let cut = blackPoint * 0.12
            y = max(0, (y - cut) / (1 - cut))
        } else if blackPoint < 0 {
            let lift = -blackPoint * 0.12
            y = lift + y * (1 - lift)
        }
        if highlightLift > 0 {
            let t = max(0, (y - 0.5) / 0.5)
            y += highlightLift * 0.5 * t * (1 - y)
        }
        if brightness != 0 {
            y = pow(max(y, 0), pow(2, -brightness * 0.7))
        }
        if contrast != 0 {
            // An S around mid-grey that keeps both ends; slope 1 + c/2 in the middle.
            y -= min(max(contrast, -1), 1) * 0.08 * sin(2 * .pi * y)
        }
        return min(max(y, 0), 1)
    }

    /// 256 RGB triples of Float32.
    func tableData(count: Int = 256) -> Data {
        var table = [Float32]()
        table.reserveCapacity(count * 3)
        for index in 0..<count {
            let v = Float32(value(at: Double(index) / Double(count - 1)))
            table.append(contentsOf: [v, v, v])
        }
        return table.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

// MARK: - Decoding and export

/// A rendered, full-resolution copy of an edited photo in the temporary directory
/// (for "Save as Copy"). The caller moves or deletes the file.
nonisolated struct EditedImageFile: Sendable {
    let url: URL
    let type: UTType
    let pixelSize: CGSize
}

nonisolated enum EditImageIO {
    /// Decodes `url` with its EXIF orientation applied, longest side at most `maxPixelSize`.
    static func decodeOriented(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 16),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Source pixels needed so the *edited* image comes out about `outputLongSide` long
    /// (a crop keeps only part of the source).
    static func sourceDecodeSize(outputLongSide: Int, recipe: EditRecipe) -> Int {
        let crop = recipe.crop ?? .full
        let fraction = max(min(max(crop.width, crop.height), 1), 0.05)
        let scale = EditGeometry.straightenScale(canvas: CGSize(width: 4, height: 3), degrees: recipe.straighten)
        return Int((Double(outputLongSide) / fraction * scale).rounded(.up))
    }

    /// Renders the full-resolution edited photo at `url` into a temporary file, in the
    /// source's format where that is JPEG, HEIC or PNG (else JPEG), keeping its metadata
    /// (orientation reset, since the pixels are now upright). nil if it cannot be read.
    @concurrent
    static func renderEditedImage(sourceURL url: URL, recipe: EditRecipe) async -> EditedImageFile? {
        await DriveIO.run(on: DriveIO.media) { cancellation in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0,
                  var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            else { return nil }
            guard !cancellation.isCancelled,
                  let image = decodeOriented(url: url, maxPixelSize: max(width, height)),
                  let rendered = EditRenderer.render(image, recipe: recipe)
            else { return nil }

            let sourceType = (CGImageSourceGetType(source) as String?).flatMap(UTType.init)
            let type: UTType = if let sourceType, sourceType.conforms(to: .heic) || sourceType.conforms(to: .png) {
                sourceType
            } else {
                .jpeg
            }
            properties[kCGImagePropertyOrientation] = 1
            if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
            properties[kCGImagePropertyPixelWidth] = nil
            properties[kCGImagePropertyPixelHeight] = nil
            properties[kCGImageDestinationLossyCompressionQuality] = 0.92

            let folder = FileManager.default.temporaryDirectory.appending(path: "EditedCopies", directoryHint: .isDirectory)
            let name = (url.deletingPathExtension().lastPathComponent) + " (Edited)"
            let ext = type.preferredFilenameExtension ?? "jpg"
            let output = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                .appending(path: "\(name).\(ext)", directoryHint: .notDirectory)
            do {
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                return nil
            }
            guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return EditedImageFile(url: output, type: type, pixelSize: CGSize(width: rendered.width, height: rendered.height))
        }
    }
}
