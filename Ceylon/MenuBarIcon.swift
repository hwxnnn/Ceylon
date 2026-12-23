import AppKit
import CoreImage

enum MenuBarIcon {
    static let image = makeImage(isAwake: false)
    static let activeImage = makeImage(isAwake: true)

    private static func makeImage(isAwake: Bool) -> NSImage {
        // Convert the supplied artwork's luminance into the system template mask.
        guard let url = Bundle.main.url(forResource: "menubar", withExtension: "png"),
              let source = CIImage(contentsOf: url),
              let mask = CIFilter(name: "CIMaskToAlpha", parameters: [kCIInputImageKey: source])?.outputImage,
              let rendered = CIContext().createCGImage(mask, from: CGRect(x: 130, y: 240, width: 1080, height: 730)) else {
            return NSImage(systemSymbolName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer",
                           accessibilityDescription: "Ceylon")!
        }
        let artwork: CGImage
        if isAwake,
           let context = CGContext(data: nil, width: rendered.width, height: rendered.height,
                                   bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.draw(rendered, in: CGRect(x: 0, y: 0, width: rendered.width, height: rendered.height))
            // Work in the supplied artwork's coordinates, with the origin at its top left.
            context.translateBy(x: -130, y: source.extent.height - 240)
            context.scaleBy(x: 1, y: -1)

            // Fill the cup's face, overlapping its outline while retaining the open rim and handle.
            let cup = CGMutablePath()
            cup.move(to: CGPoint(x: 166, y: 422))
            cup.addCurve(to: CGPoint(x: 940, y: 422), control1: CGPoint(x: 330, y: 510),
                         control2: CGPoint(x: 780, y: 510))
            cup.addCurve(to: CGPoint(x: 742, y: 864), control1: CGPoint(x: 960, y: 650),
                         control2: CGPoint(x: 870, y: 830))
            cup.addCurve(to: CGPoint(x: 357, y: 864), control1: CGPoint(x: 640, y: 906),
                         control2: CGPoint(x: 465, y: 906))
            cup.addCurve(to: CGPoint(x: 166, y: 422), control1: CGPoint(x: 205, y: 810),
                         control2: CGPoint(x: 150, y: 620))
            cup.closeSubpath()
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(cup)
            context.fillPath()

            // Cut the label out of the filled face so it remains transparent in either appearance.
            let label = CGMutablePath()
            label.move(to: CGPoint(x: 777, y: 598))
            label.addCurve(to: CGPoint(x: 865, y: 589), control1: CGPoint(x: 810, y: 595),
                           control2: CGPoint(x: 842, y: 583))
            label.addCurve(to: CGPoint(x: 924, y: 651), control1: CGPoint(x: 885, y: 600),
                           control2: CGPoint(x: 917, y: 624))
            label.addLine(to: CGPoint(x: 938, y: 772))
            label.addCurve(to: CGPoint(x: 880, y: 839), control1: CGPoint(x: 940, y: 808),
                           control2: CGPoint(x: 913, y: 832))
            label.addLine(to: CGPoint(x: 799, y: 850))
            label.addCurve(to: CGPoint(x: 719, y: 799), control1: CGPoint(x: 754, y: 858),
                           control2: CGPoint(x: 727, y: 838))
            label.addLine(to: CGPoint(x: 705, y: 690))
            label.addCurve(to: CGPoint(x: 777, y: 598), control1: CGPoint(x: 696, y: 647),
                           control2: CGPoint(x: 734, y: 605))
            label.closeSubpath()
            context.setBlendMode(.clear)
            context.setLineWidth(10)
            context.setLineJoin(.round)
            context.addPath(label)
            context.drawPath(using: .fillStroke)

            // The edge blends into the filled cup and outlines the parts hanging beyond it.
            context.setBlendMode(.normal)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(28)
            context.addPath(label)
            context.strokePath()
            artwork = context.makeImage() ?? rendered
        } else {
            artwork = rendered
        }
        // The artwork is far larger than the menu bar and is redrawn often, so scale it once to three times its displayed size.
        let size = NSSize(width: 24, height: 16.2)
        let small = CGContext(data: nil, width: 72, height: 49, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        small?.interpolationQuality = .high
        small?.draw(artwork, in: CGRect(x: 0, y: 0, width: 72, height: 49))
        let image = NSImage(cgImage: small?.makeImage() ?? artwork, size: size)
        image.isTemplate = true
        return image
    }
}
