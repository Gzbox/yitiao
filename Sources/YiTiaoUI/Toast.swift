import AppKit
import YiTiaoCore

/// 光标旁闪一下的小提示，像输入法切换中英文时那样。不接收鼠标和键盘。
public final class Toast {
  private let panel: NSPanel
  private let label = NSTextField(labelWithString: "")
  private var hiding: Task<Void, Never>?

  public init() {
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    let background = NSVisualEffectView()
    background.material = .popover
    background.state = .active
    background.wantsLayer = true
    background.layer?.cornerRadius = 8
    background.layer?.masksToBounds = true
    label.font = .systemFont(ofSize: 13, weight: .medium)
    background.addSubview(label)
    panel.contentView = background
  }

  public func show(_ text: String, near target: Target?, for duration: Duration = .milliseconds(1400)) {
    hiding?.cancel()
    label.stringValue = text
    label.sizeToFit()
    let size = CGSize(width: label.frame.width + 24, height: label.frame.height + 14)
    label.setFrameOrigin(CGPoint(x: 12, y: 7))
    let around = target?.caret ?? target?.windowFrame
    let screen = NSScreen.screens.first { around.map($0.frame.intersects) ?? $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let area = screen?.visibleFrame ?? .zero
    panel.setFrame(Self.frame(size: size, caret: target?.caret, window: target?.windowFrame, area: area), display: true)
    setAlpha(1, in: 0)
    panel.orderFrontRegardless()
    NSAccessibility.post(
      element: panel, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    hiding = Task { [weak self] in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      self?.setAlpha(0, in: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2)
      try? await Task.sleep(for: .milliseconds(250))
      if !Task.isCancelled { self?.panel.orderOut(nil) }
    }
  }

  /// 淡出到一半又要显示时，直接设透明度拦不住，要用零时长的动画顶掉。
  private func setAlpha(_ alpha: CGFloat, in seconds: TimeInterval) {
    NSAnimationContext.runAnimationGroup { $0.duration = seconds; panel.animator().alphaValue = alpha }
  }

  /// 光标下面放得下就放下面，否则放上面；不知道光标在哪就放在窗口下方居中。
  static func frame(size: CGSize, caret: CGRect?, window: CGRect?, area: CGRect) -> CGRect {
    var origin: CGPoint
    if let caret {
      let below = caret.minY - 6 - size.height
      origin = CGPoint(x: caret.minX, y: below >= area.minY ? below : caret.maxY + 6)
    } else {
      let window = window ?? area
      origin = CGPoint(x: window.midX - size.width / 2, y: window.minY + 80)
    }
    origin.x = min(max(origin.x, area.minX + 8), area.maxX - size.width - 8)
    origin.y = min(max(origin.y, area.minY + 8), area.maxY - size.height - 8)
    return CGRect(origin: origin, size: size)
  }
}
