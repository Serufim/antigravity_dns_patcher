import AppKit
let directory = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
let bounds = NSRect(x: 0, y: 0, width: 1024, height: 1024)
NSColor.clear.setFill(); bounds.fill()
let tile = NSBezierPath(roundedRect: bounds.insetBy(dx: 32, dy: 32), xRadius: 210, yRadius: 210)
NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.25, alpha: 1), ending: NSColor(calibratedRed: 0.16, green: 0.36, blue: 0.51, alpha: 1))!.draw(in: tile, angle: -45)
for (text, size, y, color) in [("AG", CGFloat(360), CGFloat(390), NSColor.white), ("unlock", CGFloat(148), CGFloat(218), NSColor(calibratedRed: 0.47, green: 0.94, blue: 0.80, alpha: 1))] {
 let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color]
 let string = text as NSString
 let width = string.size(withAttributes: attributes).width
 string.draw(at: NSPoint(x: (1024-width)/2, y: y), withAttributes: attributes)
}
image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: directory + "/icon_512x512@2x.png"))
