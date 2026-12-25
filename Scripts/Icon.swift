import AppKit
let target = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for base in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = base*scale
        let img = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
              bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: img)!
        let t = NSAffineTransform()
        t.scale(by: CGFloat(n)/1024)
        t.concat()
        let panel = NSBezierPath(roundedRect: NSRect(x: 104,y: 106,width: 816,height: 816), xRadius: 184,yRadius: 184)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.shadowOffset = NSSize(width: 0,height: -17)
        shadow.shadowBlurRadius = 22
        shadow.set()
        NSColor.blue.setFill()
        panel.fill()
        NSGraphicsContext.restoreGraphicsState()
        let a = NSColor(srgbRed: 91/255, green: 144/255, blue: 1, alpha: 1)
        let b = NSColor(srgbRed: 44/255, green: 60/255, blue: 195/255, alpha: 1)
        NSGradient(starting: a, ending: b)!.draw(in: panel,angle: -65)
        NSColor.white.withAlphaComponent(0.18).setStroke()
        panel.lineWidth = 4
        panel.stroke()
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = 68
        for sign: CGFloat in [1,-1] {
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { .init(x:512-sign*x, y:514+sign*y) }
            path.move(to: pt(-219,98)); path.line(to: pt(219,98))
            path.move(to: pt(99,218)); path.line(to: pt(219,98)); path.line(to: pt(99,-22))
        }
        NSColor.white.setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try img.representation(using:.png, properties:[:])!.write(to:target.appendingPathComponent(name))
    }
}
