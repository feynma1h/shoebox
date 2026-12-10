#!/usr/bin/env swift
// Generates a fake "external drive" folder of test media, entirely offline.
// Usage: swift scripts/make-sample-media.swift <output-dir> [photoCount]
// Produces dated JPEG/PNG/HEIC photos (with EXIF capture dates spread over ~3 years,
// portrait + landscape + panorama) in nested folders, plus a few short H.264 videos (the
// landscape clip and MVI_0001 with a quiet tone, so mute can be tried; the portrait clip silent).

import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-sample-media.swift <output-dir> [photoCount]"); exit(1) }
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let photoCount = args.count > 2 ? Int(args[2]) ?? 120 : 120
let fm = FileManager.default

func render(width: Int, height: Int, hue: CGFloat, label: String) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func color(_ h: CGFloat, _ b: CGFloat) -> CGColor {
        // crude HSB -> RGB
        let i = Int(h * 6) % 6, f = h * 6 - CGFloat(Int(h * 6)), q = 1 - f * 0.6, t = 1 - (1 - f) * 0.6, p: CGFloat = 0.4
        let (r, g, bl): (CGFloat, CGFloat, CGFloat) = [(1, t, p), (q, 1, p), (p, 1, t), (p, q, 1), (t, p, 1), (1, p, q)][i]
        return CGColor(srgbRed: r * b, green: g * b, blue: bl * b, alpha: 1)
    }
    let gradient = CGGradient(colorsSpace: nil, colors: [color(hue, 1), color(fmod(hue + 0.12, 1), 0.55)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.25))
    for k in 0..<6 {
        let r = CGFloat(min(width, height)) * (0.08 + 0.05 * CGFloat(k))
        ctx.fillEllipse(in: CGRect(x: CGFloat(width) * CGFloat(k) / 6, y: CGFloat(height) * abs(sin(CGFloat(k) + hue * 9)) * 0.7, width: r, height: r))
    }
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(min(width, height)) / 9, nil)
    let text = NSAttributedString(string: label, attributes: [kCTFontAttributeName as NSAttributedString.Key: font, kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 1, alpha: 1)])
    ctx.textPosition = CGPoint(x: CGFloat(width) * 0.06, y: CGFloat(height) * 0.08)
    CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
    return ctx.makeImage()!
}

let exifFormatter = DateFormatter()
exifFormatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
exifFormatter.locale = Locale(identifier: "en_US_POSIX")

func setFileDates(_ url: URL, _ date: Date) {
    try? fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
}

let folders = ["", "Trips/Japan 2024", "Trips/Iceland", "Family", "Family/Birthdays", "Camera/DCIM/100APPLE", "Scans"]
let sizes = [(1600, 1200), (1200, 1600), (1920, 1080), (1080, 1920), (3000, 1000), (1400, 1400)]
let now = Date()
var seed: UInt64 = 42
func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }

for i in 0..<photoCount {
    // Clustered dates: bursts of photos on the same day, spread over ~3 years.
    let cluster = i / 6
    let date = now.addingTimeInterval(-Double(cluster) * 86400 * (3 + rnd() * 50).rounded() / 3 - rnd() * 30000 - Double(i) * 60)
    let folder = folders[cluster % folders.count]
    let dir = folder.isEmpty ? out : out.appendingPathComponent(folder, isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let (w, h) = sizes[i % sizes.count]
    let (ext, type): (String, UTType) = i % 7 == 3 ? ("png", .png) : (i % 5 == 4 ? ("heic", .heic) : ("jpg", .jpeg))
    let name = String(format: "IMG_%04d.%@", i + 1, ext)
    let url = dir.appendingPathComponent(name)
    let image = render(width: w, height: h, hue: CGFloat(rnd()), label: "\(i + 1)")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { continue }
    // Every 9th file has no EXIF date (falls back to file dates).
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
    if i % 9 != 8 {
        props[kCGImagePropertyExifDictionary] = [
            kCGImagePropertyExifDateTimeOriginal: exifFormatter.string(from: date),
            kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifExposureTime: 1.0 / 120, kCGImagePropertyExifISOSpeedRatings: [100],
            kCGImagePropertyExifFocalLength: 24.0, kCGImagePropertyExifLensModel: "Sample Lens 24mm f/1.8",
        ] as [CFString: Any]
        props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Shoebox", kCGImagePropertyTIFFModel: "SampleCam 1"] as [CFString: Any]
    }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    CGImageDestinationFinalize(dest)
    // File dates intentionally differ from EXIF (copied "today") except for the no-EXIF ones.
    setFileDates(url, i % 9 == 8 ? date : now.addingTimeInterval(-Double(i)))
}

// Non-media + hidden files the scanner must ignore.
try? "not media".write(to: out.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
try? "junk".write(to: out.appendingPathComponent(".hidden.jpg"), atomically: true, encoding: .utf8)
try? "corrupt".write(to: out.appendingPathComponent("Scans/broken.jpg"), atomically: true, encoding: .utf8)

/// A quiet sine tone as LPCM sample buffers, so a video has sound to mute.
let audioRate = 44_100
let audioFormat: CMAudioFormatDescription = {
    var asbd = AudioStreamBasicDescription(mSampleRate: Float64(audioRate), mFormatID: kAudioFormatLinearPCM,
                                           mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                           mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                                           mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    return format!
}()

func toneBuffer(start: Int, count: Int, pitch: Double) -> CMSampleBuffer {
    var samples = [Int16](repeating: 0, count: count)
    for i in 0..<count {
        samples[i] = Int16(sin(2 * .pi * pitch * Double(start + i) / Double(audioRate)) * 4000)
    }
    var block: CMBlockBuffer?
    let bytes = count * 2
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                       customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
    samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
    var buffer: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: audioFormat,
                                                         sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(audioRate)),
                                                         packetDescriptions: nil, sampleBufferOut: &buffer)
    return buffer!
}

/// `pitch` adds a tone of that frequency (Hz) as a sound track; nil writes a silent video.
func makeVideo(_ url: URL, seconds: Int, width: Int, height: Int, hue: CGFloat, date: Date, pitch: Double? = nil) {
    try? fm.removeItem(at: url)
    let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    let meta = AVMutableMetadataItem()
    meta.keySpace = .common; meta.key = AVMetadataKey.commonKeyCreationDate as NSString
    meta.value = ISO8601DateFormatter().string(from: date) as NSString
    writer.metadata = [meta]
    // Written as fast as the loop goes, sound and picture in turn: neither input then waits
    // for the other to catch up.
    input.expectsMediaDataInRealTime = true
    writer.add(input)
    let audio = pitch.map { _ in
        AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
                                                               AVSampleRateKey: audioRate, AVEncoderBitRateKey: 64_000])
    }
    if let audio {
        audio.expectsMediaDataInRealTime = true
        writer.add(audio)
    }
    writer.startWriting(); writer.startSession(atSourceTime: .zero)
    let fps = 15
    let samplesPerFrame = audioRate / fps
    for frame in 0..<(seconds * fps) {
        // The sound for this frame's time, interleaved with the picture.
        if let audio, let pitch {
            while !audio.isReadyForMoreMediaData { usleep(2000) }
            audio.append(toneBuffer(start: frame * samplesPerFrame, count: samplesPerFrame, pitch: pitch))
        }
        while !input.isReadyForMoreMediaData { usleep(2000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        guard let buffer = pb else { continue }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(render(width: width, height: height, hue: fmod(hue + CGFloat(frame) / CGFloat(seconds * fps), 1), label: "video \(frame / fps)s"), in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    audio?.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    setFileDates(url, date)
}

try! fm.createDirectory(at: out.appendingPathComponent("Videos"), withIntermediateDirectories: true)
makeVideo(out.appendingPathComponent("Videos/clip_landscape.mov"), seconds: 6, width: 1280, height: 720, hue: 0.1, date: now.addingTimeInterval(-86400 * 2), pitch: 440)
makeVideo(out.appendingPathComponent("Videos/clip_portrait.mov"), seconds: 4, width: 720, height: 1280, hue: 0.6, date: now.addingTimeInterval(-86400 * 40))
makeVideo(out.appendingPathComponent("Trips/Japan 2024/MVI_0001.mov"), seconds: 3, width: 640, height: 480, hue: 0.85, date: now.addingTimeInterval(-86400 * 200), pitch: 660)
print("Wrote sample media to \(out.path)")
