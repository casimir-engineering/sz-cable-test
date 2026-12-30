// Renders the SZ Cable Test icon at any square pixel size, in the family of ShenzhenPDF and ShenzhenQR:
// warm backdrop, blue tile, white Shenzhen signature. Here the tile carries a USB-C plug.
//
//   swift make-icon.swift <out.png> <pixel-size>
import AppKit

guard CommandLine.arguments.count == 3, let pixelSize = Int(CommandLine.arguments[2]), pixelSize > 0 else {
    FileHandle.standardError.write(
        "usage: make-icon.swift <out.png> <pixel-size>\n".data(using: .utf8)!
    )
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let size = CGFloat(pixelSize)
let scale = size / 1024.0

func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
    NSPoint(x: x * scale, y: y * scale)
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
    NSRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1.0) -> NSColor {
    NSColor(calibratedRed: red / 255.0, green: green / 255.0, blue: blue / 255.0, alpha: alpha)
}

func documentPath(offsetX: CGFloat = 0, offsetY: CGFloat = 0) -> NSBezierPath {
    NSBezierPath(roundedRect: rect(200 + offsetX, 200 + offsetY, 624, 624), xRadius: 30 * scale, yRadius: 30 * scale)
}

func drawText(_ text: String, y: CGFloat, font: NSFont, tracking: CGFloat = 0) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let shadow = NSShadow()
    shadow.shadowColor = color(0, 48, 142, 0.22)
    shadow.shadowBlurRadius = 7 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -3 * scale)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white,
        .paragraphStyle: paragraph,
        .kern: tracking * scale,
        .shadow: shadow,
    ]
    NSAttributedString(string: text, attributes: attributes).draw(in: rect(250, y, 524, 220))
}

guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                    pixelsWide: pixelSize,
                                    pixelsHigh: pixelSize,
                                    bitsPerSample: 8,
                                    samplesPerPixel: 4,
                                    hasAlpha: true,
                                    isPlanar: false,
                                    colorSpaceName: .deviceRGB,
                                    bytesPerRow: 0,
                                    bitsPerPixel: 0) else {
    fatalError("failed to create bitmap")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high
NSGraphicsContext.current?.shouldAntialias = true

let canvas = rect(0, 0, 1024, 1024)
NSColor.clear.setFill()
canvas.fill()

let backdrop = NSGradient(colorsAndLocations:
    (color(255, 251, 250), 0.0),
    (color(255, 222, 218), 0.46),
    (color(240, 84, 78), 1.0))!
backdrop.draw(in: canvas, angle: -38)

let glow = NSGradient(colorsAndLocations:
    (color(255, 255, 255, 0.72), 0.0),
    (color(255, 255, 255, 0.0), 1.0))!
glow.draw(in: rect(-160, 490, 760, 700), relativeCenterPosition: NSPoint(x: -0.25, y: 0.25))

let castShadow = NSShadow()
castShadow.shadowColor = color(12, 70, 155, 0.30)
castShadow.shadowBlurRadius = 54 * scale
castShadow.shadowOffset = NSSize(width: 0, height: -25 * scale)
NSGraphicsContext.current?.saveGraphicsState()
castShadow.set()
color(0, 74, 196).setFill()
documentPath(offsetX: 18, offsetY: -18).fill()
NSGraphicsContext.current?.restoreGraphicsState()

let rearPage = documentPath(offsetX: 22, offsetY: -18)
NSGradient(starting: color(0, 73, 190), ending: color(0, 112, 236))!
    .draw(in: rearPage, angle: 92)

let page = documentPath()
NSGradient(colorsAndLocations:
    (color(24, 151, 255), 0.0),
    (color(4, 111, 244), 0.50),
    (color(0, 79, 215), 1.0))!
    .draw(in: page, angle: 104)

let topHighlight = NSBezierPath()
topHighlight.move(to: point(330, 824))
topHighlight.line(to: point(694, 824))
topHighlight.lineWidth = max(1, 5 * scale)
topHighlight.lineCapStyle = .round
color(144, 216, 255, 0.72).setStroke()
topHighlight.stroke()

// A USB-C plug seen from the front: the round shell and the tongue inside it.
let shell = NSBezierPath(roundedRect: rect(332, 672, 360, 104), xRadius: 52 * scale, yRadius: 52 * scale)
shell.lineWidth = max(1, 22 * scale)
color(255, 255, 255, 0.95).setStroke()
shell.stroke()
color(255, 255, 255, 0.95).setFill()
NSBezierPath(roundedRect: rect(396, 710, 232, 28), xRadius: 14 * scale, yRadius: 14 * scale).fill()

let hanziFont = NSFont(name: "PingFangSC-Semibold", size: 190 * scale)
    ?? NSFont.systemFont(ofSize: 190 * scale, weight: .bold)
let pdfFont = NSFont.systemFont(ofSize: 126 * scale, weight: .heavy)
drawText("深圳", y: 444, font: hanziFont)
drawText("Cable", y: 214, font: pdfFont, tracking: 2)

NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [.compressionFactor: 0.92]) else {
    FileHandle.standardError.write("failed to encode PNG\n".data(using: .utf8)!)
    exit(1)
}
try png.write(to: outputURL)
