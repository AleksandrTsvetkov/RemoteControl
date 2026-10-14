import Cocoa
let size = 180
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor(calibratedRed: 17/255, green: 19/255, blue: 19/255, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: size, height: size)).fill()
NSColor(calibratedRed: 233/255, green: 193/255, blue: 129/255, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 33, y: 33, width: 114, height: 114)).fill()
NSColor(calibratedRed: 17/255, green: 19/255, blue: 19/255, alpha: 1).setFill()
let path = NSBezierPath(); path.move(to: NSPoint(x: 76, y: 60)); path.line(to: NSPoint(x: 118, y: 90)); path.line(to: NSPoint(x: 76, y: 120)); path.close(); path.fill()
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

