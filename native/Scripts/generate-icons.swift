// Created by Cory McCabe
// iPhone and Watch apply their own system masks to the full-bleed Satin artwork.
import AppKit

let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let icons = native.appendingPathComponent("Assets.xcassets/AppIcon.appiconset")
let watch = native.appendingPathComponent("WatchAssets.xcassets/AppIcon.appiconset")
let master = try Data(contentsOf: icons.appendingPathComponent("ios-1024.png"))
guard let bitmap = NSBitmapImageRep(data: master), let artwork = bitmap.cgImage,
      artwork.width == 1024, artwork.height == 1024, !bitmap.hasAlpha else {
    fatalError("Expected opaque 1024 × 1024 Satin artwork in ios-1024.png")
}

try master.write(to: watch.appendingPathComponent("ios-1024.png"), options: .atomic)

// Keep the Mac tile inset by 80 pixels on the 1024-point design grid.
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = CGRect(x: 80, y: 80, width: 864, height: 864)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 189, cornerHeight: 189, transform: nil))
    context.clip()
    context.interpolationQuality = .high
    context.draw(artwork, in: tile)
    let output = NSBitmapImageRep(cgImage: context.makeImage()!)
    let png = output.representation(using: .png, properties: [:])!
    try png.write(to: icons.appendingPathComponent("mac-\(pixels).png"), options: .atomic)
}
