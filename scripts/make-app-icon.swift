#!/usr/bin/env swift
// Renders the Shoebox app icon (a box with photo prints peeking out) into the asset catalog.
// Usage: swift scripts/make-app-icon.swift   (run from the repo root)

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let iconset = URL(fileURLWithPath: "Shoebox/Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [r / 255, g / 255, b / 255, a])! }

/// Draws the artwork in a 1024-unit space. `inset` > 0 draws the macOS-style rounded tile.
func draw(size: Int, macTile: Bool) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    ctx.interpolationQuality = .high

    let tile = macTile ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: macTile ? 185 : 0, cornerHeight: macTile ? 185 : 0, transform: nil)
    if macTile {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.3))
        ctx.addPath(tilePath); ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    // Background: warm sky gradient.
    let bg = CGGradient(colorsSpace: srgb, colors: [rgb(255, 214, 122), rgb(255, 138, 92), rgb(236, 82, 110)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])

    // Work in tile-relative units.
    ctx.translateBy(x: tile.minX, y: tile.minY)
    ctx.scaleBy(x: tile.width / 1024, y: tile.height / 1024)

    // Photo prints fanned out of the box.
    func print_(center: CGPoint, angle: CGFloat, top: CGColor, bottom: CGColor) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle)
        let frame = CGRect(x: -170, y: -200, width: 340, height: 400)
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgb(60, 20, 20, 0.35))
        ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 22, cornerHeight: 22, transform: nil)); ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let picture = frame.insetBy(dx: 24, dy: 24)
        ctx.addPath(CGPath(roundedRect: picture, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.clip()
        let g = CGGradient(colorsSpace: srgb, colors: [top, bottom] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: picture.maxY), end: CGPoint(x: 0, y: picture.minY), options: [])
        ctx.setFillColor(rgb(255, 255, 255, 0.9)); ctx.fillEllipse(in: CGRect(x: 40, y: 70, width: 70, height: 70)) // sun
        ctx.setFillColor(rgb(255, 255, 255, 0.35))
        ctx.move(to: CGPoint(x: picture.minX, y: picture.minY)); ctx.addLine(to: CGPoint(x: -40, y: 20)); ctx.addLine(to: CGPoint(x: 30, y: -60)); ctx.addLine(to: CGPoint(x: 80, y: -10)); ctx.addLine(to: CGPoint(x: picture.maxX, y: -110)); ctx.addLine(to: CGPoint(x: picture.maxX, y: picture.minY)); ctx.closePath(); ctx.fillPath()
        ctx.restoreGState()
    }
    print_(center: CGPoint(x: 330, y: 610), angle: 0.26, top: rgb(120, 200, 255), bottom: rgb(60, 110, 230))
    print_(center: CGPoint(x: 700, y: 610), angle: -0.24, top: rgb(160, 235, 170), bottom: rgb(30, 160, 130))
    print_(center: CGPoint(x: 512, y: 660), angle: 0.02, top: rgb(255, 190, 220), bottom: rgb(170, 90, 230))

    // The box: body + lid lip.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(70, 20, 30, 0.4))
    let body = CGRect(x: 172, y: 150, width: 680, height: 360)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 44, cornerHeight: 44, transform: nil)); ctx.clip()
    let bodyGradient = CGGradient(colorsSpace: srgb, colors: [rgb(255, 250, 240), rgb(246, 228, 205)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bodyGradient, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(70, 20, 30, 0.3))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 140, y: 440, width: 744, height: 96), cornerWidth: 30, cornerHeight: 30, transform: nil)); ctx.setFillColor(rgb(255, 253, 248)); ctx.fillPath()
    ctx.restoreGState()
    // Label plate on the box.
    ctx.addPath(CGPath(roundedRect: CGRect(x: 412, y: 250, width: 200, height: 96), cornerWidth: 18, cornerHeight: 18, transform: nil))
    ctx.setStrokeColor(rgb(214, 170, 130)); ctx.setLineWidth(12); ctx.strokePath()
    ctx.setFillColor(rgb(214, 170, 130)); ctx.fillEllipse(in: CGRect(x: 494, y: 280, width: 36, height: 36))

    ctx.restoreGState()
    return ctx.makeImage()!
}

func write(_ image: CGImage, _ name: String) {
    let dest = CGImageDestinationCreateWithURL(iconset.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

write(draw(size: 1024, macTile: false), "icon-ios-1024.png")
var images: [[String: String]] = [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-ios-1024.png"]]
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-mac-\(points)@\(scale)x.png"
        write(draw(size: points * scale, macTile: true), name)
        images.append(["idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: iconset.appendingPathComponent("Contents.json"))
print("icon written")
