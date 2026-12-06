// Draws the pixel-art map icon: swift make_icon.swift <out.iconset>
import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

// 16×16 map: W/w water, G/g land, S sand path, R/r/o pin, K outline
let art = [
    "KKKKKKKKKKKKKKKK",
    "KWWwWWWWWWWWGGWK",
    "KWGGGWWwWWWGGgGK",
    "KGGgGGWWWWGGGGGK",
    "KGGGGSSSWWWGGWWK",
    "KWGGGGWSWwWWWWWK",
    "KWWGWWWSSSWWRRWK",
    "KWwWWWWWWSWRRRRK",
    "KWWGGGWWWSWRooRK",
    "KWGGgGGWWSSRRRRK",
    "KWGGGGGGWWWWRRWK",
    "KWWGGgGGWwWWWrWK",
    "KWWWGGGWWWWGGrGK",
    "KWwWWGWWWWGGgGGK",
    "KWWWWWWWWWWGGGWK",
    "KKKKKKKKKKKKKKKK",
]
let palette: [Character: (CGFloat, CGFloat, CGFloat)] = [
    "W": (0.20, 0.55, 0.95), "w": (0.55, 0.80, 1.00),
    "G": (0.25, 0.78, 0.38), "g": (0.15, 0.58, 0.28),
    "S": (0.98, 0.85, 0.45),
    "R": (0.95, 0.22, 0.25), "r": (0.70, 0.10, 0.15), "o": (1.0, 1.0, 1.0),
    "K": (0.10, 0.12, 0.18),
]

func render(_ size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setShouldAntialias(false)
    ctx.interpolationQuality = .none
    let s = CGFloat(size)
    let inset = s * 0.1                        // macOS icon margin
    let cell = (s - 2 * inset) / 16
    for (row, line) in art.enumerated() {
        for (col, ch) in line.enumerated() {
            guard let (r, g, b) = palette[ch] else { continue }
            // skip the corners for a slightly rounded pixel frame
            if (row == 0 || row == 15) && (col == 0 || col == 15) { continue }
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
            let y = s - inset - CGFloat(row + 1) * cell   // CG origin is bottom-left
            ctx.fill(CGRect(x: inset + CGFloat(col) * cell, y: y, width: cell.rounded(.up), height: cell.rounded(.up)))
        }
    }
    return ctx.makeImage()!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, render(base * scale), nil)
        CGImageDestinationFinalize(dest)
    }
}
