import Foundation

nonisolated struct InfoRow: Identifiable, Equatable, Sendable {
    let label: String
    let value: String
    var id: String { label }
}

nonisolated struct InfoSection: Identifiable, Equatable, Sendable {
    let title: String
    let rows: [InfoRow]
    var id: String { title }
}

/// The card at the top of the info panel, laid out like the one in Photos:
/// date and name, camera and format, lens and size, then the exposure strip.
nonisolated struct InfoSummary: Equatable, Sendable {
    /// "Friday • 30 Oct 2026 • 8:59 AM"
    var dateLine: String
    var filename: String
    var camera: String?
    /// "JPEG", "HEIC", "H.264" …
    var badges: [String]
    var lens: String?
    /// "2 MP • 1600 × 1200 • 58 KB" for a photo, "720p • 1280 × 720 • 1 MB" for a video.
    var specs: String
    /// "ISO 100", "24 mm", "ƒ/1.8", "1/120 s" for a photo; frame rate and duration for a video.
    var exposure: [String]
}

/// Text formatting for the viewer chrome and info panel.
nonisolated enum ViewerFormat {
    static func position(index: Int, count: Int) -> String {
        "\((index + 1).formatted()) of \(count.formatted())"
    }

    // MARK: Title (top of the viewer)

    /// The date line above the media, worded the way Photos words it: "Today", "Yesterday",
    /// the weekday for the rest of the past week, "30 October" earlier in the same year and
    /// "5 March 2023" for other years.
    static func titleDate(_ date: Date, relativeTo now: Date = .now, calendar: Calendar = .current,
                          locale: Locale = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? .max
        switch daysAgo {
        case 0, 1:
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.dateTimeStyle = .named
            let text = formatter.localizedString(from: DateComponents(day: -daysAgo))
            return text.prefix(1).uppercased(with: locale) + text.dropFirst()
        case 2...6:
            return date.formatted(style.weekday(.wide))
        default:
            if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
                return date.formatted(style.day().month(.wide))
            }
            return date.formatted(style.day().month(.wide).year())
        }
    }

    /// The time line under the date: "8:59 AM".
    static func titleTime(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute())
    }

    // MARK: Values

    static func number(_ value: Double, maxFractionDigits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(0...maxFractionDigits)))
    }

    /// "1/250 s" for fast shutter speeds, "2 s" for long exposures.
    static func exposure(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds >= 0.4 { return "\(number(seconds)) s" }
        return "1/\(Int((1 / seconds).rounded())) s"
    }

    static func aperture(_ fNumber: Double) -> String { "ƒ/\(number(fNumber))" }

    static func focalLength(_ millimetres: Double) -> String { "\(number(millimetres)) mm" }

    static func megapixels(width: Int, height: Int) -> String {
        let value = Double(width) * Double(height) / 1_000_000
        return "\(number(value, maxFractionDigits: value >= 10 ? 0 : 1)) MP"
    }

    static func dimensions(width: Int, height: Int) -> String { "\(width) × \(height)" }

    /// "0:07", "12:34", "1:02:03".
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        let ss = s < 10 ? "0\(s)" : "\(s)"
        guard h > 0 else { return "\(m):\(ss)" }
        return "\(h):\(m < 10 ? "0\(m)" : "\(m)"):\(ss)"
    }

    static func frameRate(_ fps: Double) -> String { "\(number(fps, maxFractionDigits: 2)) fps" }

    static func coordinates(latitude: Double, longitude: Double) -> String {
        func part(_ value: Double, _ positive: String, _ negative: String) -> String {
            "\(abs(value).formatted(.number.precision(.fractionLength(5))))° \(value >= 0 ? positive : negative)"
        }
        return "\(part(latitude, "N", "S")), \(part(longitude, "E", "W"))"
    }

    static func fileSize(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    static func camera(make: String?, model: String?) -> String? {
        let make = make?.trimmingCharacters(in: .whitespaces) ?? ""
        let model = model?.trimmingCharacters(in: .whitespaces) ?? ""
        if make.isEmpty && model.isEmpty { return nil }
        if make.isEmpty || model.localizedCaseInsensitiveContains(make) { return model }
        if model.isEmpty { return make }
        return "\(make) \(model)"
    }

    /// "JPEG" for IMG_1.jpg, "HEIC" for IMG_1.heic: the format badge on the info card.
    static func formatBadge(filename: String) -> String? {
        let ext = (filename as NSString).pathExtension.uppercased()
        switch ext {
        case "": return nil
        case "JPG", "JPE": return "JPEG"
        case "TIF": return "TIFF"
        default: return ext
        }
    }

    /// "720p", "1080p", "4K", "8K" for the usual video frame sizes; nil for anything else.
    static func videoResolution(width: Int, height: Int) -> String? {
        switch min(width, height) {
        case 480: return "480p"
        case 720: return "720p"
        case 1080: return "1080p"
        case 2160: return "4K"
        case 4320: return "8K"
        default: return nil
        }
    }

    // MARK: Info panel

    /// The card at the top of the info panel. Lines without data are left out.
    static func infoSummary(item: MediaItem, details: MediaDetails?, calendar: Calendar = .current,
                            locale: Locale = .current) -> InfoSummary {
        let date = details?.captureDate ?? item.date
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let dateLine = [
            date.formatted(style.weekday(.wide)),
            date.formatted(style.day().month(.abbreviated).year()),
            titleTime(date, calendar: calendar, locale: locale),
        ].joined(separator: " • ")

        var specs: [String] = []
        let width = details?.pixelWidth ?? item.pixelWidth
        let height = details?.pixelHeight ?? item.pixelHeight
        if let width, let height, width > 0, height > 0 {
            if item.kind == .photo {
                specs.append(megapixels(width: width, height: height))
            } else if let resolution = videoResolution(width: width, height: height) {
                specs.append(resolution)
            }
            specs.append(dimensions(width: width, height: height))
        }
        specs.append(fileSize(item.fileSize))

        var badges: [String] = []
        var exposure: [String] = []
        switch item.kind {
        case .photo:
            if let badge = formatBadge(filename: item.filename) { badges.append(badge) }
            if let iso = details?.iso { exposure.append("ISO \(iso)") }
            if let focal = details?.focalLength, focal > 0 { exposure.append(focalLength(focal)) }
            if let fNumber = details?.aperture, fNumber > 0 { exposure.append(aperture(fNumber)) }
            if let time = details?.exposureTime, time > 0 { exposure.append(self.exposure(time)) }
        case .video:
            let codec = details?.videoCodec?.trimmingCharacters(in: .whitespaces) ?? ""
            if !codec.isEmpty {
                badges.append(codec)
            } else if let badge = formatBadge(filename: item.filename) {
                badges.append(badge)
            }
            if let fps = details?.frameRate, fps > 0 { exposure.append(frameRate(fps)) }
            // A trimmed video shows how long it plays.
            let full = details?.duration ?? item.duration
            var length = full
            if let trim = EditStore.shared.trim(for: item) {
                length = (full.map(trim.clamped(toDuration:)) ?? trim).length
            }
            if let seconds = length, seconds > 0 { exposure.append(duration(seconds)) }
        }

        let lens = details?.lensModel?.trimmingCharacters(in: .whitespaces) ?? ""
        return InfoSummary(dateLine: dateLine, filename: item.filename,
                           camera: camera(make: details?.cameraMake, model: details?.cameraModel),
                           badges: badges, lens: lens.isEmpty ? nil : lens,
                           specs: specs.joined(separator: " • "), exposure: exposure)
    }

    /// What the info panel lists under the summary card, with rows that have no data left out.
    /// Location is text only: a map or a place name would need the network.
    static func infoSections(item: MediaItem, details: MediaDetails?, sourceName: String?) -> [InfoSection] {
        var sections: [InfoSection] = []
        func add(_ title: String, _ pairs: [(String, String?)]) {
            let rows = pairs.compactMap { label, value -> InfoRow? in
                guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return InfoRow(label: label, value: value)
            }
            if !rows.isEmpty { sections.append(InfoSection(title: title, rows: rows)) }
        }

        let fileExtension = (item.filename as NSString).pathExtension.uppercased()
        var coordinate: String?
        if let latitude = details?.latitude, let longitude = details?.longitude {
            coordinate = coordinates(latitude: latitude, longitude: longitude)
        }
        add("Location", [("Coordinates", coordinate)])
        add("File", [
            ("Drive", sourceName),
            ("Folder", item.folderPath.isEmpty ? "/" : item.folderPath),
            ("Kind", fileExtension.isEmpty ? nil : "\(fileExtension) \(item.kind == .video ? "video" : "image")"),
            ("Color Profile", details?.colorProfile),
            ("Modified", item.modificationDate.formatted(date: .abbreviated, time: .shortened)),
        ])
        return sections
    }
}
