import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Shoebox

/// A throw-away "drive" plus an app-storage directory, both inside the temp directory.
nonisolated struct Fixture {
    let base: URL
    var drive: URL { base.appending(path: "drive", directoryHint: .isDirectory) }
    var storage: URL { base.appending(path: "storage", directoryHint: .isDirectory) }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "shoebox-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: base)
    }

    func url(_ relativePath: String) -> URL {
        drive.appending(path: relativePath, directoryHint: .notDirectory)
    }

    @discardableResult
    func write(_ relativePath: String, data: Data = Data("not media".utf8)) throws -> URL {
        let url = url(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Writes a real, decodable image. `exifDate` is "yyyy:MM:dd HH:mm:ss".
    @discardableResult
    func writeImage(
        _ relativePath: String,
        type: UTType = .jpeg,
        width: Int = 64,
        height: Int = 48,
        exifDate: String? = nil,
        exifOffset: String? = nil,
        orientation: Int? = nil,
        camera: Bool = false,
        modified: Date? = nil
    ) throws -> URL {
        let url = url(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = try Self.makeImage(width: width, height: height)

        var exif: [CFString: Any] = [:]
        if let exifDate { exif[kCGImagePropertyExifDateTimeOriginal] = exifDate }
        if let exifOffset { exif[kCGImagePropertyExifOffsetTimeOriginal] = exifOffset }
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        if camera {
            exif[kCGImagePropertyExifFNumber] = 2.8
            exif[kCGImagePropertyExifExposureTime] = 0.004
            exif[kCGImagePropertyExifFocalLength] = 35.0
            exif[kCGImagePropertyExifISOSpeedRatings] = [400]
            exif[kCGImagePropertyExifLensModel] = "Test Lens 35mm"
            properties[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "Shoebox", kCGImagePropertyTIFFModel: "Fixture Cam",
            ] as [CFString: Any]
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S",
                kCGImagePropertyGPSLongitude: 70.25, kCGImagePropertyGPSLongitudeRef: "W",
            ] as [CFString: Any]
        }
        if !exif.isEmpty { properties[kCGImagePropertyExifDictionary] = exif }

        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        if let modified { try setModified(modified, relativePath) }
        return url
    }

    func setModified(_ date: Date, _ relativePath: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url(relativePath).path(percentEncoded: false))
    }

    /// Left half red, right half blue: lets tests check orientation handling.
    static func makeImage(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    /// Writes a short real H.264 movie (2 s, 15 fps, 320×240).
    @discardableResult
    func writeVideo(_ relativePath: String) async throws -> URL {
        let url = url(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let width = 320, height = 240
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let address = CVPixelBufferGetBaseAddress(buffer) {
                memset(address, Int32(40 + frame * 6), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }
}

/// Folds a scanner event stream into the state `Library` would end up with.
nonisolated struct ScanOutcome {
    var entries: [String: IndexEntry]
    var discovered: Set<String> = []
    var refined: Set<String> = []
    var removed: Set<String> = []
    var found = 0
    var finished = false
    var unreachable = false

    var paths: Set<String> { Set(entries.keys) }

    static func run(
        _ scanner: SourceScanner = SourceScanner(),
        root: URL,
        sourceID: UUID,
        known: [String: IndexEntry] = [:]
    ) async -> ScanOutcome {
        var outcome = ScanOutcome(entries: known)
        for await event in scanner.events(root: root, sourceID: sourceID, known: known) {
            switch event {
            case .discovered(let entries, let found):
                for entry in entries {
                    outcome.entries[entry.item.relativePath] = entry
                    outcome.discovered.insert(entry.item.relativePath)
                }
                outcome.found = found
            case .enumerationFinished(let removedPaths, let found):
                for path in removedPaths { outcome.entries[path] = nil }
                outcome.removed.formUnion(removedPaths)
                outcome.found = found
            case .refined(let entries):
                for entry in entries {
                    outcome.entries[entry.item.relativePath] = entry
                    outcome.refined.insert(entry.item.relativePath)
                }
            case .finished:
                outcome.finished = true
            case .unreachable:
                outcome.unreachable = true
            }
        }
        return outcome
    }
}

nonisolated func makeItem(
    _ source: UUID,
    _ path: String,
    kind: MediaKind = .photo,
    date: TimeInterval
) -> MediaItem {
    MediaItem(
        sourceID: source, relativePath: path, kind: kind, fileSize: 10,
        date: Date(timeIntervalSinceReferenceDate: date),
        modificationDate: Date(timeIntervalSinceReferenceDate: date)
    )
}
