import CoreGraphics

/// 浮条摆在哪。只做坐标计算，便于不开窗口就能测。
/// 锚点 = 浮条左边缘 x、分隔线处的 y（屏幕坐标）。分隔线不动，原文第一行就不动：译文只往上长，原文只往下长。
enum BarPlacement {
  /// 给输入法候选窗留的高度。空间不够时候选窗可能翻到上面，挡住译文。
  static let candidateRoom: CGFloat = 88
  static let margin: CGFloat = 8
  static let gap: CGFloat = 6

  /// 别的软件全屏时程序坞不在屏幕上，但 visibleFrame 仍会扣掉它，会让浮条没法贴近底部的输入框。
  static func area(screen: CGRect, visible: CGRect, window: CGRect?) -> CGRect {
    guard let window, window.minX <= screen.minX, window.maxX >= screen.maxX, window.minY <= screen.minY else { return visible }
    return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: visible.maxY - screen.minY)
  }

  /// 窗口下部居中，并预留原文长到最高时的空间，默认位置下打长文也不用挪动。
  static func defaultAnchor(in window: CGRect, width: CGFloat, maxBelow: CGFloat) -> CGPoint {
    CGPoint(x: window.midX - width / 2, y: min(window.minY + candidateRoom + maxBelow, window.midY))
  }

  /// 贴着光标，像输入法候选窗那样：浮条里的字和光标左对齐，默认在光标下面，下面放不下就到上面。
  /// above、below 按只有一行时算，打长了也不会突然换边。
  static func caretAnchor(_ caret: CGRect, above: CGFloat, below: CGFloat, textInset: CGFloat, area: CGRect) -> CGPoint {
    let fitsBelow = caret.minY - gap - above - below - candidateRoom >= area.minY
    return CGPoint(x: caret.minX - textInset, y: fitsBelow ? caret.minY - gap - above : caret.maxY + gap + below)
  }

  /// 整个浮条连同候选窗的空间都要在可见区内。只有放不下时才挪动锚点。
  static func clamp(_ anchor: CGPoint, above: CGFloat, below: CGFloat, width: CGFloat, area: CGRect) -> CGPoint {
    let y = max(min(anchor.y, area.maxY - margin - above), area.minY + candidateRoom + below)
    let x = max(min(anchor.x, area.maxX - margin - width), area.minX + margin)
    return CGPoint(x: x.rounded(), y: y.rounded())
  }

  /// 朝光标那行伸出去，把整行盖住。浮条被拖远了就不伸，免得盖住一大片不相干的内容。
  static func covering(_ bar: CGRect, caret: CGRect?) -> CGRect {
    guard let caret, caret.height > 0, caret.minX >= bar.minX - margin, caret.minX <= bar.maxX else { return bar }
    let line = caret.insetBy(dx: 0, dy: -4)
    let distance = max(line.minY - bar.maxY, bar.minY - line.maxY)
    guard distance <= gap * 2 else { return bar }
    let bottom = min(bar.minY, line.minY), top = max(bar.maxY, line.maxY)
    return CGRect(x: bar.minX, y: bottom, width: bar.width, height: top - bottom)
  }

  static func frame(_ anchor: CGPoint, above: CGFloat, below: CGFloat, width: CGFloat) -> CGRect {
    CGRect(x: anchor.x, y: anchor.y - below, width: width, height: above + below)
  }
}
