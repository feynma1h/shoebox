import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// Reads metadata out of media files without decoding pixels.
nonisolated enum MetadataReader {
    /// The cheap subset the index stores for every item.
    struct Basics: Sendable, Equatable {
        var captureDate: Date?
        /// The capture date is a camera clock reading without a time zone (see `IndexEntry.hasFloatingDate`).
        var captureDateIsFloating = false
        /// Display dimensions, i.e. with EXIF orientation / track transform applied.
        var pixelWidth: Int?
        var pixelHeight: Int?
        var duration: TimeInterval?
    }

    // MARK: Index refinement

    /// Phase-2 refinement of one index entry. Returns nil when the file could not
    /// be reached at all (drive unplugged mid-scan): the entry must then stay
    /// unrefined so it is retried, instead of being recorded as "nothing to find".
    static func refine(_ entry: IndexEntry, root: URL) async -> IndexEntry? {
        let url = root.appending(path: entry.item.relativePath, directoryHint: .notDirectory)
        let basics: Basics?
        switch entry.item.kind {
        case .photo:
            // ImageIO reads the file synchronously: keep that off the cooperative pool.
            basics = await DriveIO.run(on: DriveIO.scan) { cancellation in
                cancellation.isCancelled ? nil : photoBasics(at: url)
            }
            // A cancelled read says nothing about the file; leave the entry unrefined.
            if basics == nil, Task.isCancelled { return nil }
        case .video:
            basics = await videoBasics(at: url)
        }
        var refined = entry
        if let basics {
            if let date = basics.captureDate {
                refined.item.date = date
                refined.hasFloatingDate = basics.captureDateIsFloating
            }
            if let width = basics.pixelWidth, let height = basics.pixelHeight {
                refined.item.pixelWidth = width
                refined.item.pixelHeight = height
            }
            if let duration = basics.duration { refined.item.duration = duration }
        } else if !(await DriveIO.isReachable(url)) {
            return nil
        }
        // Unreadable-but-present files (corrupt, unsupported codec) are marked
        // refined too: retrying them on every launch would never succeed.
        refined.isRefined = true
        return refined
    }

    static func photoBasics(at url: URL) -> Basics? {
        guard let properties = imageProperties(at: url) else { return nil }
        var basics = Basics()
        (basics.pixelWidth, basics.pixelHeight) = orientedSize(properties)
        if let capture = captureDate(properties) {
            basics.captureDate = capture.date
            basics.captureDateIsFloating = capture.isFloating
        }
        return basics
    }

    static func videoBasics(at url: URL) async -> Basics? {
        let asset = AVURLAsset.localOnly(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        var basics = Basics()
        if duration.isNumeric { basics.duration = duration.seconds }
        basics.captureDate = await creationDate(of: asset)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            (basics.pixelWidth, basics.pixelHeight) = displaySize(size, transform)
        }
        return basics
    }

    // MARK: Full details

    @concurrent
    static func details(at url: URL, kind: MediaKind) async -> MediaDetails {
        switch kind {
        case .photo: await DriveIO.run(on: DriveIO.media) { _ in photoDetails(at: url) }
        case .video: await videoDetails(at: url)
        }
    }

    private static func photoDetails(at url: URL) -> MediaDetails {
        var details = MediaDetails()
        guard let properties = imageProperties(at: url) else { return details }
        (details.pixelWidth, details.pixelHeight) = orientedSize(properties)
        details.captureDate = captureDate(properties)?.date
        details.colorProfile = properties[kCGImagePropertyProfileName as String] as? String

        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        details.cameraMake = trimmed(tiff[kCGImagePropertyTIFFMake as String])
        details.cameraModel = trimmed(tiff[kCGImagePropertyTIFFModel as String])

        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        details.lensModel = trimmed(exif[kCGImagePropertyExifLensModel as String])
        details.focalLength = number(exif[kCGImagePropertyExifFocalLength as String])
        details.aperture = number(exif[kCGImagePropertyExifFNumber as String])
        details.exposureTime = number(exif[kCGImagePropertyExifExposureTime as String])
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let iso = isos.first {
            details.iso = iso.intValue
        }

        if let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any],
           let latitude = number(gps[kCGImagePropertyGPSLatitude as String]),
           let longitude = number(gps[kCGImagePropertyGPSLongitude as String]),
           // (0, 0) is what cameras write when they have no fix.
           latitude != 0 || longitude != 0 {
            let south = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased() == "S"
            let west = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased() == "W"
            details.latitude = south ? -abs(latitude) : latitude
            details.longitude = west ? -abs(longitude) : longitude
        }
        return details
    }

    private static func videoDetails(at url: URL) async -> MediaDetails {
        var details = MediaDetails()
        let asset = AVURLAsset.localOnly(url: url)
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            details.duration = duration.seconds
        }
        details.captureDate = await creationDate(of: asset)

        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                (details.pixelWidth, details.pixelHeight) = displaySize(size, transform)
            }
            if let rate = try? await track.load(.nominalFrameRate), rate > 0 {
                details.frameRate = Double(rate)
            }
            if let description = try? await track.load(.formatDescriptions).first {
                details.videoCodec = codecName(CMFormatDescriptionGetMediaSubType(description))
            }
        }

        if let metadata = try? await asset.load(.commonMetadata) {
            details.cameraMake = await string(in: metadata, .commonIdentifierMake)
            details.cameraModel = await string(in: metadata, .commonIdentifierModel)
            if let location = await string(in: metadata, .commonIdentifierLocation),
               let coordinate = parseISO6709(location) {
                details.latitude = coordinate.latitude
                details.longitude = coordinate.longitude
            }
        }
        return details
    }

    // MARK: ImageIO helpers

    private static func imageProperties(at url: URL) -> [String: Any]? {
        // CopyProperties parses headers only; ShouldCache=false keeps ImageIO
        // from retaining anything for the hundred thousand sources we open.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any]
        else { return nil }
        return properties
    }

    private static func orientedSize(_ properties: [String: Any]) -> (Int?, Int?) {
        guard let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return (nil, nil) }
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        // Orientations 5–8 are the quarter-turn ones.
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    private static func captureDate(_ properties: [String: Any]) -> ExifDate? {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        if let text = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
           let date = parseExifDate(
               text,
               subseconds: exif[kCGImagePropertyExifSubsecTimeOriginal as String] as? String,
               offset: exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String
           ) {
            return date
        }
        if let text = exif[kCGImagePropertyExifDateTimeDigitized as String] as? String,
           let date = parseExifDate(
               text,
               subseconds: exif[kCGImagePropertyExifSubsecTimeDigitized as String] as? String,
               offset: exif[kCGImagePropertyExifOffsetTimeDigitized as String] as? String
           ) {
            return date
        }
        // TIFF DateTime is "last modified by software", but for files without
        // EXIF (scans, exports) it still beats the file system dates.
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        if let text = tiff[kCGImagePropertyTIFFDateTime as String] as? String {
            return parseExifDate(text, subseconds: nil, offset: nil)
        }
        return nil
    }

    struct ExifDate: Equatable {
        var date: Date
        /// No (valid) offset tag: `date` is the camera's clock reading placed in `WallClock.zone`.
        var isFloating: Bool
    }

    private static let gregorian = Calendar(identifier: .gregorian)

    /// Parses EXIF "yyyy:MM:dd HH:mm:ss".
    ///
    /// With an offset tag (OffsetTimeOriginal & co., written by phones and
    /// recent cameras) the result is an exact instant. Without one the text is
    /// only what the camera's clock showed, and where that clock was is
    /// unknown. Like Photos, we then take it as local time: the reading is
    /// placed in `zone`, and the result is flagged floating so that it can be
    /// moved along when the device's zone changes (see `IndexEntry.hasFloatingDate`)
    /// instead of drifting to another hour or day.
    static func exifDate(_ text: String, subseconds: String? = nil, offset: String? = nil) -> Date? {
        parseExifDate(text, subseconds: subseconds, offset: offset)?.date
    }

    static func parseExifDate(
        _ text: String,
        subseconds: String? = nil,
        offset: String? = nil,
        zone: TimeZone = WallClock.zone
    ) -> ExifDate? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 19 else { return nil }
        func field(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = field(0..<4), let month = field(5..<7), let day = field(8..<10),
              let hour = field(11..<13), let minute = field(14..<16), let second = field(17..<19),
              // Cameras with an unset clock write zeros.
              year >= 1900, (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second < 61
        else { return nil }
        var components = DateComponents()
        components.calendar = gregorian
        let fixed = offset.flatMap(timeZone(fromOffset:))
        components.timeZone = fixed ?? zone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard var date = gregorian.date(from: components) else { return nil }
        if let subseconds, let fraction = Double("0." + subseconds.trimmingCharacters(in: .whitespaces)) {
            date.addTimeInterval(fraction)
        }
        return ExifDate(date: date, isFloating: fixed == nil)
    }

    /// "+02:00" / "-0730" → fixed-offset zone.
    private static func timeZone(fromOffset text: String) -> TimeZone? {
        let digits = text.filter(\.isNumber)
        guard let sign = text.first, sign == "+" || sign == "-", digits.count == 4,
              let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2))
        else { return nil }
        return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60))
    }

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    private static func trimmed(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    // MARK: AVFoundation helpers

    private static func creationDate(of asset: AVURLAsset) async -> Date? {
        guard let item = try? await asset.load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }

    private static func string(in metadata: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first else { return nil }
        return trimmed(try? await item.load(.stringValue))
    }

    private static func displaySize(_ size: CGSize, _ transform: CGAffineTransform) -> (Int?, Int?) {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        let width = Int(abs(rect.width).rounded()), height = Int(abs(rect.height).rounded())
        return width > 0 && height > 0 ? (width, height) : (nil, nil)
    }

    static func codecName(_ code: FourCharCode) -> String {
        let scalars = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let fourCC = String(decoding: scalars, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        switch fourCC {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "dvh1", "dvhe": return "Dolby Vision HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "mp4v": return "MPEG-4"
        case "jpeg", "mjpa", "mjpb": return "Motion JPEG"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x": return "Apple ProRes"
        case "aprn", "aprh": return "Apple ProRes RAW"
        case "dvc", "dvcp", "dv5n", "dv5p": return "DV"
        default: return fourCC
        }
    }

    /// QuickTime stores locations as ISO 6709, e.g. "+37.3349-122.0090+010.000/".
    static func parseISO6709(_ text: String) -> (latitude: Double, longitude: Double)? {
        var parts: [String] = []
        var current = ""
        for character in text {
            if character == "+" || character == "-" {
                if !current.isEmpty { parts.append(current) }
                current = String(character)
            } else if character.isNumber || character == "." {
                current.append(character)
            } else {
                break
            }
        }
        if !current.isEmpty { parts.append(current) }
        guard parts.count >= 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]),
              abs(latitude) <= 90, abs(longitude) <= 180
        else { return nil }
        return (latitude, longitude)
    }
}
