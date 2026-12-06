// Zeichnet das App-Icon (Dodo mit Übertragungspfeilen) mit der gemeinsamen Vorlage Scripts/DodoMarke.swift
// (DodoMarke 1.0, Quelle: Repo dodo-marke) und schreibt alle Größen nach App/Resources/Assets.xcassets/AppIcon.appiconset.
// Hier stehen nur Palette und Zeichen; den Dodo nie hier ändern, siehe dodo-marke/README.md.
// Aufruf im Projektordner:
//   swiftc -O -parse-as-library Scripts/DodoMarke.swift Scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon
import AppKit

// Farbe der Fläche: Blau.
let palette = DodoPalette(gradientTop: 0x38BDF8, gradientMid: 0x2563EB, gradientBottom: 0x1E3A8A,
                          base: 0x1D4ED8, wingShade: 0xDBEAFE, eye: 0x1E3A8A)

// Zeichen: Übertragungspfeile, hoch und runter. Maße relativ zum Feld unten rechts.
func transferArrows(ctx: CGContext, field: CGRect) {
    func arrow(x: CGFloat, from: CGFloat, to: CGFloat, alpha: CGFloat) {
        let up = to > from
        let head: CGFloat = 62
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: from))
        path.addLine(to: CGPoint(x: x, y: to - (up ? 18 : -18)))
        ctx.addPath(path)
        ctx.setStrokeColor(dodoColor(0xFFFFFF, alpha))
        ctx.setLineWidth(42)
        ctx.setLineCap(.round)
        ctx.strokePath()
        let tip = CGMutablePath()
        tip.move(to: CGPoint(x: x - head, y: to - (up ? head : -head)))
        tip.addLine(to: CGPoint(x: x, y: to))
        tip.addLine(to: CGPoint(x: x + head, y: to - (up ? head : -head)))
        ctx.addPath(tip)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
    arrow(x: field.minX + 166, from: field.minY + 40, to: field.minY + 270, alpha: 0.95)
    arrow(x: field.minX + 280, from: field.minY + 270, to: field.minY + 40, alpha: 0.6)
}

@main
struct MakeIcon {
    static func main() throws {
        let folder = CommandLine.arguments.count > 1
            ? URL(fileURLWithPath: CommandLine.arguments[1])
            : URL(fileURLWithPath: "App/Resources/Assets.xcassets/AppIcon.appiconset")
        try writeDodoAppIconSet(palette: palette, folder: folder, emblem: transferArrows)
    }
}
