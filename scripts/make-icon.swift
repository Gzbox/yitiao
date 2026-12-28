// 画程序图标：上面一行亮的是译文，下面一行淡的是原文。
// 用法：swift scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

func draw(_ side: Int) -> Data {
  let image = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
  // 以下坐标都按 1024 画布。
  let scale = NSAffineTransform()
  scale.scale(by: CGFloat(side) / 1024)
  scale.concat()

  let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
  NSGradient(
    starting: NSColor(red: 0.24, green: 0.55, blue: 0.47, alpha: 1),
    ending: NSColor(red: 0.13, green: 0.35, blue: 0.30, alpha: 1))!.draw(in: plate, angle: -90)

  let text = NSAttributedString(string: "译", attributes: [
    .font: NSFont(name: "PingFangSC-Semibold", size: 400) ?? .boldSystemFont(ofSize: 400),
    .foregroundColor: NSColor.white,
  ])
  let size = text.size()
  text.draw(at: NSPoint(x: 512 - size.width / 2, y: 590 - size.height / 2))
  NSColor.white.withAlphaComponent(0.45).setFill()
  NSBezierPath(roundedRect: NSRect(x: 292, y: 262, width: 440, height: 56), xRadius: 28, yRadius: 28).fill()

  NSGraphicsContext.restoreGraphicsState()
  return image.representation(using: .png, properties: [:])!
}

let output = URL(filePath: CommandLine.arguments[1])
let iconset = FileManager.default.temporaryDirectory.appending(path: "YiTiao-\(getpid()).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
  try draw(points).write(to: iconset.appending(path: "icon_\(points)x\(points).png"))
  try draw(points * 2).write(to: iconset.appending(path: "icon_\(points)x\(points)@2x.png"))
}
let iconutil = try Process.run(
  URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", "-o", output.path, iconset.path])
iconutil.waitUntilExit()
if iconutil.terminationStatus != 0 { fatalError("iconutil 失败") }
