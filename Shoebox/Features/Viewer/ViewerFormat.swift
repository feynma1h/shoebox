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

/// Text formatting for the viewer chrome and info panel.
nonisolated enum ViewerFormat {
    static func position(index: Int, count: Int) -> String {
        "\((index + 1).formatted()) of \(count.formatted())"
    }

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

    /// Everything the info panel shows, with rows that have no data left out.
    static func infoSections(item: MediaItem, details: MediaDetails?, sourceName: String?) -> [InfoSection] {
        var sections: [InfoSection] = []
        func add(_ title: String, _ pairs: [(String, String?)]) {
            let rows = pairs.compactMap { label, value -> InfoRow? in
                guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return InfoRow(label: label, value: value)
            }
            if !rows.isEmpty { sections.append(InfoSection(title: title, rows: rows)) }
        }

        let width = details?.pixelWidth ?? item.pixelWidth
        let height = details?.pixelHeight ?? item.pixelHeight
        var dimensions: String?
        if let width, let height, width > 0, height > 0 {
            dimensions = ViewerFormat.dimensions(width: width, height: height)
            if item.kind == .photo { dimensions? += "  ·  \(megapixels(width: width, height: height))" }
        }
        let duration = details?.duration ?? item.duration
        let fileExtension = (item.filename as NSString).pathExtension.uppercased()

        add("Date", [
            ("Captured", (details?.captureDate ?? item.date).formatted(date: .long, time: .shortened)),
            ("Modified", item.modificationDate.formatted(date: .abbreviated, time: .shortened)),
        ])
        add("Camera", [
            ("Camera", camera(make: details?.cameraMake, model: details?.cameraModel)),
            ("Lens", details?.lensModel),
            ("Focal Length", details?.focalLength.map(focalLength)),
            ("Aperture", details?.aperture.map(aperture)),
            ("Shutter Speed", details?.exposureTime.flatMap { $0 > 0 ? exposure($0) : nil }),
            ("ISO", details?.iso.map { "ISO \($0)" }),
        ])
        add(item.kind == .video ? "Video" : "Image", [
            ("Dimensions", dimensions),
            ("Duration", item.kind == .video ? duration.map(ViewerFormat.duration) : nil),
            ("Codec", details?.videoCodec),
            ("Frame Rate", details?.frameRate.flatMap { $0 > 0 ? frameRate($0) : nil }),
            ("Color Profile", details?.colorProfile),
        ])
        var coordinate: String?
        if let latitude = details?.latitude, let longitude = details?.longitude {
            coordinate = coordinates(latitude: latitude, longitude: longitude)
        }
        add("Location", [("Coordinates", coordinate)])
        add("File", [
            ("Drive", sourceName),
            ("Folder", item.folderPath.isEmpty ? "/" : item.folderPath),
            ("Kind", fileExtension.isEmpty ? nil : "\(fileExtension) \(item.kind == .video ? "video" : "image")"),
            ("Size", fileSize(item.fileSize)),
        ])
        return sections
    }
}
