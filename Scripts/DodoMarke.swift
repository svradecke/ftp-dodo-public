// DodoMarke 1.0
//
// Der gemeinsame Dodo für alle Dodo-Apps (Festlegung Stephan, 21.11.2026).
// Vorlage: Dodo aus ftp-dodo/Scripts/make-icon.swift (ren-dodo hat denselben Code).
//
// Was feststeht:  Form, Lage und Größe des Dodos, Fläche (macOS-Raster mit Schatten), heller Schein oben,
//                 Schnabel-, Bein- und Augenfarben. Das wird hier nicht angeboten, also auch nicht geändert.
// Was sich je App ändert:  die Palette (Farbe der Fläche) und das Zeichen (emblem) im Feld unten rechts.
//
// Verwendung:  Diese Datei unverändert nach Scripts/ der App kopieren. Das eigene Scripts/make-icon.swift
//              ruft drawDodoIcon oder writeDodoAppIconSet auf und liefert nur Palette und Zeichen.
//              Aufruf im Projektordner:  swiftc -O -parse-as-library Scripts/DodoMarke.swift Scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon
//              (Beispiele/ftp-dodo.swift und Beispiele/ren-dodo.swift zeigen den Aufbau.)
//              Bei einer neuen Version der Vorlage erneut kopieren; die Versionsnummer steht oben und in dodoMarkeVersion.
//
// Koordinaten: 1024 × 1024, Ursprung unten links, y nach oben (wie bei CoreGraphics üblich).
import AppKit

let dodoMarkeVersion = "1.0"

/// Farben einer App. Nur das darf je App anders sein.
struct DodoPalette {
    /// Verlauf der Fläche von links oben (hell) über die Mitte bis rechts unten (dunkel).
    var gradientTop: UInt32
    var gradientMid: UInt32
    var gradientBottom: UInt32
    /// Grundfarbe der Fläche; sie ist nur unter dem Schatten sichtbar (Rand der Fläche).
    var base: UInt32
    /// Flügelschatten; derselbe Ton färbt die Schwanzbüschel.
    var wingShade: UInt32
    /// Augenfarbe (dunkel, passend zur Fläche). Kein Teil der ursprünglichen Schnittstelle: ren-dodo hat ein
    /// eigenes Dunkel (0x134E4A), das nicht dem Verlaufsende entspricht, ftp-dodo (0x1E3A8A) schon.
    var eye: UInt32
}

/// Form des Icons.
enum DodoShape {
    /// Fläche nach dem macOS-Raster (824 pt im 1024er-Feld, Eckenradius 186), weicher Schatten, transparenter Rand.
    case macOS
    /// Randlos über das ganze 1024er-Feld, ohne Schatten, nicht transparent (iOS maskiert selbst).
    case iOS
}

/// Das feste Feld für das App-Zeichen, unten rechts. Es umfasst die Übertragungspfeile von ftp-dodo
/// und das Namensfeld von ren-dodo. Es darf den Körper und die rechte Fußspitze des Dodos berühren
/// (das Namensfeld von ren-dodo tut das), den Kopf und den Schnabel nie.
let dodoEmblemField = CGRect(x: 540, y: 230, width: 370, height: 300)

/// Farbe aus 0xRRGGBB, praktisch für Zeichen.
func dodoColor(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let dodoSide: CGFloat = 1024

/// Zeichnet das Icon in ein 1024er-Feld (Kontext vorher auf 1024 skalieren).
/// `emblem` bekommt den Kontext und `dodoEmblemField`; es zeichnet nur dort, nach dem Dodo und innerhalb der Fläche.
func drawDodoIcon(in ctx: CGContext, palette: DodoPalette, shape: DodoShape = .macOS,
                  emblem: (CGContext, CGRect) -> Void) {
    let space = CGColorSpaceCreateDeviceRGB()
    func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor { dodoColor(hex, alpha) }

    // Fläche
    let plate: CGRect
    let platePath: CGPath
    switch shape {
    case .macOS:
        // Fläche nach dem macOS-Raster: 824 pt im 1024er-Feld, weicher Schatten darunter.
        plate = CGRect(x: 100, y: 100, width: 824, height: 824)
        platePath = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.32))
        ctx.addPath(platePath)
        ctx.setFillColor(color(palette.base))
        ctx.fillPath()
        ctx.restoreGState()
    case .iOS:
        // Randlos und deckend: das ganze Feld, kein Schatten, keine Rundung.
        plate = CGRect(x: 0, y: 0, width: dodoSide, height: dodoSide)
        platePath = CGPath(rect: plate, transform: nil)
        ctx.saveGState()
        ctx.addPath(platePath)
        ctx.setFillColor(color(palette.base))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space,
                              colors: [color(palette.gradientTop), color(palette.gradientMid), color(palette.gradientBottom)] as CFArray,
                              locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Heller Schein oben für etwas Tiefe.
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 380, y: 900), startRadius: 0,
                           endCenter: CGPoint(x: 380, y: 900), endRadius: 620, options: [])

    // Dodo, nach rechts blickend.
    let white = color(0xFFFFFF)
    let shade = color(palette.wingShade)
    let beak = color(0xFBBF24)
    let beakDark = color(0xD97706)
    let leg = color(0xF59E0B)

    // Beine und Füße
    ctx.setStrokeColor(leg)
    ctx.setLineWidth(30)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for x in [CGFloat(380), 500] {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x, y: 330))
        p.addLine(to: CGPoint(x: x, y: 218))
        p.move(to: CGPoint(x: x - 34, y: 212))
        p.addLine(to: CGPoint(x: x, y: 224))
        p.addLine(to: CGPoint(x: x + 52, y: 212))
        ctx.addPath(p)
        ctx.strokePath()
    }

    // Schwanzbüschel
    ctx.setFillColor(shade)
    for (cx, cy, r) in [(232.0, 560.0, 54.0), (212.0, 500.0, 46.0), (262.0, 610.0, 44.0)] {
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }

    // Körper
    ctx.setFillColor(white)
    ctx.fillEllipse(in: CGRect(x: 236, y: 290, width: 400, height: 330))

    // Hals und Kopf
    let neck = CGMutablePath()
    neck.move(to: CGPoint(x: 470, y: 560))
    neck.addCurve(to: CGPoint(x: 452, y: 760), control1: CGPoint(x: 470, y: 640), control2: CGPoint(x: 440, y: 700))
    neck.addLine(to: CGPoint(x: 600, y: 760))
    neck.addCurve(to: CGPoint(x: 630, y: 500), control1: CGPoint(x: 610, y: 680), control2: CGPoint(x: 640, y: 600))
    neck.closeSubpath()
    ctx.addPath(neck)
    ctx.fillPath()
    ctx.fillEllipse(in: CGRect(x: 438, y: 668, width: 188, height: 176))

    // Flügel
    ctx.setFillColor(shade)
    let wing = CGMutablePath()
    wing.move(to: CGPoint(x: 300, y: 500))
    wing.addCurve(to: CGPoint(x: 520, y: 430), control1: CGPoint(x: 380, y: 560), control2: CGPoint(x: 500, y: 520))
    wing.addCurve(to: CGPoint(x: 300, y: 500), control1: CGPoint(x: 440, y: 350), control2: CGPoint(x: 320, y: 400))
    ctx.addPath(wing)
    ctx.fillPath()

    // Schnabel: kräftig, mit Haken nach unten
    let b = CGMutablePath()
    b.move(to: CGPoint(x: 596, y: 806))
    b.addCurve(to: CGPoint(x: 800, y: 716), control1: CGPoint(x: 690, y: 820), control2: CGPoint(x: 790, y: 790))
    b.addCurve(to: CGPoint(x: 742, y: 628), control1: CGPoint(x: 806, y: 670), control2: CGPoint(x: 780, y: 634))
    b.addCurve(to: CGPoint(x: 734, y: 690), control1: CGPoint(x: 752, y: 652), control2: CGPoint(x: 750, y: 676))
    b.addCurve(to: CGPoint(x: 604, y: 706), control1: CGPoint(x: 700, y: 712), control2: CGPoint(x: 650, y: 708))
    b.closeSubpath()
    ctx.addPath(b)
    ctx.setFillColor(beak)
    ctx.fillPath()
    // Schnabelspalt
    let slit = CGMutablePath()
    slit.move(to: CGPoint(x: 612, y: 750))
    slit.addCurve(to: CGPoint(x: 772, y: 724), control1: CGPoint(x: 680, y: 756), control2: CGPoint(x: 740, y: 748))
    ctx.addPath(slit)
    ctx.setStrokeColor(beakDark)
    ctx.setLineWidth(12)
    ctx.strokePath()

    // Auge
    ctx.setFillColor(color(palette.eye))
    ctx.fillEllipse(in: CGRect(x: 536, y: 760, width: 40, height: 40))
    ctx.setFillColor(white)
    ctx.fillEllipse(in: CGRect(x: 552, y: 778, width: 13, height: 13))

    // Zeichen der App im Feld unten rechts, mit frischem Grafikzustand.
    ctx.saveGState()
    emblem(ctx, dodoEmblemField)
    ctx.restoreGState()

    ctx.restoreGState()
}

/// Zeichnet das Icon in `pixels` × `pixels` Bildpunkte und liefert ein PNG.
/// `.macOS` hat einen transparenten Rand, `.iOS` ist deckend und hat keinen Alphakanal.
func renderDodoIcon(pixels: Int, palette: DodoPalette, shape: DodoShape = .macOS,
                    emblem: (CGContext, CGRect) -> Void) -> Data {
    let opaque = shape == .iOS
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: opaque ? 3 : 4, hasAlpha: !opaque, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = graphics.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / dodoSide, y: CGFloat(pixels) / dodoSide)
    drawDodoIcon(in: ctx, palette: palette, shape: shape, emblem: emblem)
    return rep.representation(using: .png, properties: [:])!
}

/// Schreibt alle Größen samt Contents.json in ein AppIcon.appiconset.
/// `.macOS`: 16, 32, 128, 256, 512 pt in 1× und 2×. `.iOS`: ein Bild mit 1024 px (Xcode erzeugt den Rest).
func writeDodoAppIconSet(palette: DodoPalette, shape: DodoShape = .macOS,
                         folder: URL = URL(fileURLWithPath: "App/Resources/Assets.xcassets/AppIcon.appiconset"),
                         emblem: (CGContext, CGRect) -> Void) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var images: [[String: String]] = []
    switch shape {
    case .macOS:
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try renderDodoIcon(pixels: points * scale, palette: palette, shape: shape, emblem: emblem)
                    .write(to: folder.appendingPathComponent(name))
                images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
            }
        }
    case .iOS:
        let name = "icon_1024.png"
        try renderDodoIcon(pixels: 1024, palette: palette, shape: shape, emblem: emblem)
            .write(to: folder.appendingPathComponent(name))
        images.append(["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": name])
    }
    let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("Contents.json"))
    try #"{"info":{"author":"xcode","version":1}}"#.data(using: .utf8)!
        .write(to: folder.deletingLastPathComponent().appendingPathComponent("Contents.json"))
    print("Icon geschrieben nach \(folder.path) (DodoMarke \(dodoMarkeVersion), \(shape))")
}
