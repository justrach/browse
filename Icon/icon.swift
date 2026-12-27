// Draw the Browse icon at 2×, then downsample for clean edges in the master PNG.
// Run from the repo root with swift Icon/icon.swift Icon/browse.png Icon/Sun.png
import AppKit

let output = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("browse.png")
typealias Rect = CGRect
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    NSColor(
        srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: alpha
    ).cgColor
}

guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { fatalError("Missing sRGB") }
func bitmap(_ size: Int) -> CGContext {
    guard
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("Could not create bitmap") }
    return context
}

let c = bitmap(2048)
c.translateBy(x: 0, y: 2048)
c.scaleBy(x: 2, y: -2)

func layer(_ clip: CGPath? = nil, _ draw: () -> Void) {
    c.saveGState()
    defer { c.restoreGState() }
    if let clip {
        c.addPath(clip)
        c.clip()
    }
    draw()
}

func linear(_ start: CGPoint, _ end: CGPoint, _ colors: [CGColor], _ stops: [CGFloat]? = nil) {
    guard let g = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: stops) else { return }
    c.drawLinearGradient(
        g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func spot(_ center: CGPoint, _ radius: CGFloat, _ colors: [CGColor], _ stops: [CGFloat]? = nil) {
    guard let g = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: stops) else { return }
    c.drawRadialGradient(
        g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
        options: [.drawsAfterEndLocation])
}

func fill(_ path: CGPath, _ color: CGColor) {
    c.setFillColor(color)
    c.addPath(path)
    c.fillPath()
}

func shadow(_ path: CGPath, _ offset: CGFloat, _ blur: CGFloat, _ shade: CGColor) {
    layer {
        c.setShadow(offset: CGSize(width: 0, height: -2 * offset), blur: 2 * blur, color: shade)
        fill(path, shade.copy(alpha: 1) ?? shade)
    }
}

// Four identical continuous corners on the macOS icon grid.
func tile(_ inset: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let side = 512 - inset
    let radius = side * 0.64
    path.move(to: pt(512, inset))
    for i in 0..<4 {
        let t = CGAffineTransform(translationX: 512, y: 512).rotated(by: CGFloat(i) * .pi / 2)
        let a = side - radius
        path.addLine(to: pt(a, -side), transform: t)
        path.addCurve(
            to: pt(side, -a), control1: pt(side - radius * 0.19, -side),
            control2: pt(side, -side + radius * 0.19), transform: t)
    }
    path.closeSubpath()
    return path
}

let plate = tile(90)
shadow(plate, 14, 26, color(0x060E24, 0.29))
layer(plate) {
    linear(pt(380, 90), pt(600, 932), [color(0xB2C8E7), color(0x364C69), color(0x040812)])
}
layer(tile(94)) {
    linear(pt(440, 95), pt(650, 904), [color(0x35C7F8), color(0x0D73ED), color(0x1840B7)])
    spot(pt(214, 110), 485, [color(0xBBEBFF, 0.35), color(0x9AC1FF, 0)])
    spot(pt(825, 756), 388, [color(0x0069E3, 0.22), color(0x1E5EAF, 0)])
    spot(pt(151, 718), 416, [color(0x12EAC1, 0.16), color(0x278592, 0)])
    linear(
        pt(512, 93), pt(512, 928), [color(0xFFFFFF, 0.35), color(0xFFFFFF, 0), color(0, 0), color(0, 0.32)],
        [0, 0.04, 0.95, 1])
}

// The top edges slope toward the binding. The gap reads at small sizes.
let leaf = CGMutablePath()
leaf.move(to: pt(241, 274))
leaf.addCurve(to: pt(300, 220), control1: pt(241, 237), control2: pt(267, 213))
leaf.addLine(to: pt(420, 244))
leaf.addCurve(to: pt(495, 328), control1: pt(472, 254), control2: pt(495, 283))
leaf.addLine(to: pt(495, 726))
leaf.addCurve(to: pt(432, 789), control1: pt(495, 766), control2: pt(471, 789))
leaf.addLine(to: pt(311, 789))
leaf.addCurve(to: pt(241, 719), control1: pt(267, 789), control2: pt(241, 762))
leaf.closeSubpath()

for right in [false, true] {
    layer {
        if right {
            c.translateBy(x: 1024, y: 0)
            c.scaleBy(x: -1, y: 1)
        }
        shadow(leaf, 27, 42, color(0x030818, 0.42))
        shadow(leaf, 9, 12, color(0x010E31, 0.40))
        layer {
            c.translateBy(x: 0, y: 7)
            fill(leaf, color(0xA0B4C8))
        }
        layer(leaf) {
            linear(pt(267, 216), pt(429, 798), [color(0xFFFFFF), color(0xF6FBFF), color(0xE0EDF7)])
            linear(pt(380, 400), pt(495, 400), [color(0x7097BC, 0), color(0x557FA9, right ? 0.34 : 0.22)])
            spot(pt(494, 402), 203, [color(0xFCBA5A, 0.45), color(0xFFA21B, 0)])
            linear(pt(241, 400), pt(266, 400), [color(0xFFFFFF, 0.95), color(0xFFFFFF, 0)])
            c.setLineWidth(7)
            c.setStrokeColor(color(0xFFFFFF, 0.70))
            c.addPath(leaf)
            c.strokePath()
        }
    }
}

// Join the curves at the tips and valleys to keep a soft silhouette at Dock sizes.
let sun = CGMutablePath()
func radial(_ r: CGFloat, _ angle: CGFloat, _ tangent: CGFloat = 0) -> CGPoint {
    let x = cos(angle), y = sin(angle)
    return pt(512 + r * x - tangent * y, 451 + r * y + tangent * x)
}
let step = CGFloat.pi / 8
let tip: CGFloat = 200
let valley: CGFloat = 162
sun.move(to: radial(tip, 0))
for n in 0..<8 {
    let a = CGFloat(n) * 2 * step
    sun.addCurve(to: radial(valley, a + step),
                 control1: radial(tip, a, 38), control2: radial(valley, a + step, -23))
    sun.addCurve(to: radial(tip, a + step * 2),
                 control1: radial(valley, a + step, 23), control2: radial(tip, a + step * 2, -38))
}
sun.closeSubpath()
shadow(sun, 19, 25, color(0x8C4409, 0.36))
shadow(sun, 5, 8, color(0x8C4409, 0.19))
layer(sun) {
    spot(pt(452, 360), 301, [color(0xFFDE62), color(0xFFBF16), color(0xFF920A), color(0xE96709)],
         [0, 0.48, 0.82, 1])
    c.setShadow(offset: CGSize(width: 6, height: -10), blur: 45, color: color(0xFFFADE, 0.98))
    let edge = CGMutablePath()
    edge.addRect(Rect(x: 0, y: 0, width: 1024, height: 1024))
    edge.addPath(sun)
    c.addPath(edge)
    c.setFillColor(color(0xFFDE7A))
    c.fillPath(using: .evenOdd)
    c.setShadow(offset: .zero, blur: 0, color: nil)
    layer {
        c.translateBy(x: 427, y: 346)
        c.rotate(by: -0.66)
        c.scaleBy(x: 1.38, y: 0.8)
        spot(.zero, 46, [color(0xFFFBEA, 0.78), color(0xFFFEED, 0.28), color(0xFFFEED, 0)], [0, 0.46, 1])
    }
    c.setLineWidth(6)
    c.addPath(sun)
    c.replacePathWithStrokedPath()
    c.clip()
    linear(pt(430, 259), pt(510, 628), [color(0xFFFBE7, 0.86), color(0xFFE39D, 0.17), color(0xFFCB66, 0.8)])
}

for x: CGFloat in [462, 562] {
    let eye = CGPath(ellipseIn: Rect(x: x - 17, y: 412, width: 34, height: 64), transform: nil)
    shadow(eye, 5, 8, color(0x9A3704, 0.52))
    layer(eye) {
        spot(pt(x - 5, 422), 50, [color(0x47455A), color(0x101024), color(0x080714)])
        spot(pt(x - 5, 423), 6, [color(0xFFFFFF, 0.90), color(0xEBF0FF, 0)])
        spot(pt(x + 8, 465), 14, [color(0x73401C, 0.4), color(0xFFAE4C, 0)])
    }
}

guard let artwork = c.makeImage() else { fatalError("Drawing failed") }
let final = bitmap(1024)
final.interpolationQuality = .high
final.draw(artwork, in: Rect(x: 0, y: 0, width: 1024, height: 1024))
guard let image = final.makeImage(),
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
else { fatalError("PNG encoding failed") }
try data.write(to: output, options: .atomic)

// The idle task panel uses just the sun, tinted by the current window.
if let file = CommandLine.arguments.dropFirst(2).first {
    let stamp = bitmap(256)
    stamp.scaleBy(x: 0.6, y: -0.6)
    stamp.translateBy(x: 128 / 0.6 - 512, y: -128 / 0.6 - 451)
    stamp.addPath(sun)
    for x: CGFloat in [462, 562] {
        stamp.addEllipse(in: Rect(x: x - 17, y: 412, width: 34, height: 64))
    }
    stamp.fillPath(using: .evenOdd)
    guard let mask = stamp.makeImage(),
          let png = NSBitmapImageRep(cgImage: mask).representation(using: .png, properties: [:])
    else { fatalError("Sun encoding failed") }
    try png.write(to: URL(fileURLWithPath: file), options: .atomic)
}
