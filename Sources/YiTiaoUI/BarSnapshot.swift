import AppKit
import YiTiaoCore

/// 不开窗口，把浮条当前状态画成 PNG。真实背景是半透明材质，离屏画不出来，这里用纯色代替；光标也不会画出来。
public enum BarSnapshot {
  /// composing 是还没选定的拼音，接在原文后面显示。
  public static func png(session: BarSession, dark: Bool, composing: String = "", english: Bool = false, scale: CGFloat = 2) -> Data? {
    let bar = BarView(session: session, progressDelay: nil)
    if english { bar.input.shiftTapped() }
    if !composing.isEmpty {
      let end = NSRange(location: (composing as NSString).length, length: 0)
      bar.input.setMarkedText(composing, selectedRange: end, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    let desk = Desk(frame: NSRect(x: 0, y: 0, width: BarView.width + 48, height: bar.above + bar.below + 48))
    desk.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    bar.frame = desk.bounds.insetBy(dx: 24, dy: 24)
    desk.addSubview(bar)
    // 拼音下划线只有放进窗口才会画。这个窗口从不显示。
    let window = NSWindow(contentRect: desk.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = desk
    window.makeFirstResponder(bar.input)
    return capture(desk, scale: scale)?.representation(using: .png, properties: [:])
  }

  /// 把一个已经放进窗口的视图画成位图。
  static func capture(_ desk: NSView, scale: CGFloat) -> NSBitmapImageRep? {
    desk.layoutSubtreeIfNeeded()
    let size = desk.bounds.size
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    bitmap.size = size
    // 先画一遍，标签的内部子视图这时才会建出来。
    desk.cacheDisplay(in: desk.bounds, to: bitmap)
    hideDuplicateLabels(in: desk)
    desk.cacheDisplay(in: desk.bounds, to: bitmap)
    return bitmap
  }

  /// macOS 27 的标签离屏时会自己画一遍、内部子视图再画一遍，颜色变深一倍。只在截图里去掉一份。
  private static func hideDuplicateLabels(in view: NSView) {
    for child in view.subviews {
      if view is NSTextField { child.removeFromSuperview() } else { hideDuplicateLabels(in: child) }
    }
  }

  private final class Desk: NSView {
    override func draw(_ dirtyRect: NSRect) {
      let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      NSColor(white: dark ? 0.08 : 0.84, alpha: 1).setFill()
      bounds.fill()
      let shadow = NSShadow()
      shadow.shadowBlurRadius = 16
      shadow.shadowOffset = NSSize(width: 0, height: -5)
      shadow.shadowColor = .black.withAlphaComponent(0.25)
      shadow.set()
      NSColor(white: dark ? 0.17 : 0.97, alpha: 1).setFill()
      let radius = BarView.cornerRadius
      NSBezierPath(roundedRect: bounds.insetBy(dx: 24, dy: 24), xRadius: radius, yRadius: radius).fill()
    }
  }
}
