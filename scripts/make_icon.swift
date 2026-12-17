// Render the 1024×1024 Warm Editorial app icon: obsidian squircle, ivory acoustic bars, vermilion record dot.
//   swift scripts/make_icon.swift <out.png>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)
else { fatalError("could not allocate bitmap") }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

// macOS icon grid: 824pt body inset in the 1024 canvas, 185pt corner radius.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// Warm obsidian vertical gradient.
NSGradient(
    starting: NSColor(srgbRed: 0.145, green: 0.133, blue: 0.122, alpha: 1),
    ending: NSColor(srgbRed: 0.082, green: 0.075, blue: 0.067, alpha: 1)
)!.draw(in: squircle, angle: -90)

// Subtle top-lit specular inner border.
let insetBody = body.insetBy(dx: 3, dy: 3)
let rim = NSBezierPath(roundedRect: insetBody, xRadius: 182, yRadius: 182)
NSColor(srgbRed: 0.98, green: 0.976, blue: 0.96, alpha: 0.13).setStroke()
rim.lineWidth = 4
rim.stroke()

// Five symmetrical rounded-cap warm ivory acoustic bars.
let barHeights: [CGFloat] = [148, 304, 428, 260, 140]
let barWidth: CGFloat = 52
let barGap: CGFloat = 46
let totalWidth = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * barGap
let startX = (CGFloat(size) - totalWidth) / 2
let centerY = CGFloat(size) / 2 - 8

let ivory = NSColor(srgbRed: 0.98, green: 0.976, blue: 0.96, alpha: 1)
let mutedIvory = NSColor(srgbRed: 0.98, green: 0.976, blue: 0.96, alpha: 0.82)

for (i, h) in barHeights.enumerated() {
    let x = startX + CGFloat(i) * (barWidth + barGap)
    let rect = NSRect(x: x, y: centerY - h / 2, width: barWidth, height: h)
    let bar = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
    (i == 2 ? ivory : mutedIvory).setFill()
    bar.fill()
}

// Signature warm vermilion recording dot in the upper right quadrant.
let dotCenter = NSPoint(x: 742, y: 744)
let haloRect = NSRect(x: dotCenter.x - 64, y: dotCenter.y - 64, width: 128, height: 128)
NSGradient(
    starting: NSColor(srgbRed: 0.85, green: 0.33, blue: 0.22, alpha: 0.36),
    ending: NSColor(srgbRed: 0.85, green: 0.33, blue: 0.22, alpha: 0.0)
)!.draw(in: NSBezierPath(ovalIn: haloRect), relativeCenterPosition: .zero)

let dotRect = NSRect(x: dotCenter.x - 38, y: dotCenter.y - 38, width: 76, height: 76)
NSColor(srgbRed: 0.847, green: 0.325, blue: 0.224, alpha: 1).setFill()
NSBezierPath(ovalIn: dotRect).fill()

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png encode failed") }
try! png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
