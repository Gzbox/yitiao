import AppKit
import Observation
import YiTiaoCore

/// 浮条窗口：显示位置、键盘焦点。
public final class BarPanelController: BarPresenter {
  private static let offsetKey = "YiTiao.barOffset."
  private static let fade: TimeInterval = 0.12

  let panel: BarPanel
  let view: BarView
  private let session: BarSession
  private let defaults: UserDefaults
  private var target: Target?
  /// 想放的位置。实际位置可能因为放不下而临时挪开，内容变短后会回来。
  private(set) var anchor = CGPoint.zero
  private var dragOrigin: CGPoint?
  private var isHiding = false
  /// 键盘已经还了，画面还留着。
  private var isAside = false
  /// 正在淡出。每次开始或打断都换一个号，过期的收尾不算数。
  private var isLeaving = false
  private var leaving = 0

  public convenience init(session: BarSession) { self.init(session: session, defaults: .standard) }

  init(session: BarSession, defaults: UserDefaults) {
    self.session = session
    self.defaults = defaults
    view = BarView(session: session)
    panel = BarPanel(content: view)
    panel.onKeyChange = { [weak self] in self?.keyChanged() }
    view.onResize = { [weak self] in self?.position() }
    view.onDrag = { [weak self] in self?.drag(by: $0, ended: $1) }
    // 本程序没有激活，修饰键事件不一定会派发到输入框，在派发之前看最可靠。
    _ = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] event in
      if let self, panel.isKeyWindow { view.input.watch(event) }
      return event
    }
    observe()
  }

  /// 露在屏幕上时的位置；还没看清是不是在打拼音、藏着时为 nil。
  package var shownFrame: CGRect? { panel.isVisible && panel.alphaValue > 0 ? panel.frame : nil }

  // MARK: 显示与隐藏

  public func show(near target: Target?, takingKeyboard: Bool) {
    comeBack()
    prepare(near: target)
    setAlpha(session.isProbing ? 0 : 1)
    // 本程序没有激活，普通的 orderFront 不保证能盖住别人的窗口。
    panel.orderFrontRegardless()
    guard takingKeyboard else { return }
    panel.makeKey()
    // 已经在打字时再设一次，可能打断没选定的拼音。
    if panel.firstResponder !== view.input { panel.makeFirstResponder(view.input) }
    if panel.isKeyWindow, !session.hasKeyboard { session.keyboardGained() }
  }

  /// 露面前先把内容和位置备好，否则会闪一下上次的内容。
  func prepare(near target: Target?) {
    if target != self.target || !panel.isVisible { place(for: target) }
    view.render()
    position()
  }

  public func hide() {
    guard panel.isVisible, !isHiding else { return }
    if isAside { fadeOut(); return }
    isHiding = true
    panel.orderOut(nil)
    isHiding = false
    view.input.backToChinese()
    // session 总是先改 phase 再调 hide，所以这里上报不会被当成“点了别处”。
    session.keyboardLost()
  }

  public func stepAside(coveringInput: Bool) {
    guard panel.isVisible, !isHiding, !isAside else { return }
    isAside = true
    isHiding = true
    // 键盘只有在窗口收起时才会还回去。收起后马上原样放回，中间不会画出空档。
    panel.orderOut(nil)
    panel.takesKeyboard = false
    panel.ignoresMouseEvents = true
    if coveringInput { panel.stretch(to: BarPlacement.covering(panel.frame, caret: target?.caret)) }
    panel.orderFrontRegardless()
    isHiding = false
    session.keyboardLost()
    if !coveringInput { fadeOut() }
  }

  /// 键盘已经还了，画面淡出去。硬切会让人觉得闪了一下。
  private func fadeOut() {
    guard !isLeaving else { return }
    isLeaving = true
    leaving += 1
    let turn = leaving
    NSAnimationContext.runAnimationGroup { context in
      context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.fade
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.isLeaving, self.leaving == turn else { return }
        self.isHiding = true
        self.panel.orderOut(nil)
        self.isHiding = false
        self.comeBack()
        self.view.input.backToChinese()
      }
    }
  }

  /// 直接设透明度拦不住进行中的淡出，要用零时长的动画顶掉它。
  private func setAlpha(_ alpha: CGFloat) {
    NSAnimationContext.runAnimationGroup { $0.duration = 0; panel.animator().alphaValue = alpha }
  }

  private func comeBack() {
    guard isAside else { return }
    isAside = false
    if isLeaving {
      isLeaving = false
      leaving += 1
      // 先保持看不见，等换好新内容再由 show 露面，否则会闪一下上一句。
      setAlpha(0)
    }
    panel.unstretch()
    panel.takesKeyboard = true
    panel.ignoresMouseEvents = false
  }

  private func keyChanged() {
    if panel.isKeyWindow {
      session.keyboardGained()
    } else if !isHiding, panel.isVisible {
      session.keyboardLost()
    }
  }

  private func observe() {
    withObservationTracking {
      // 让出键盘后画面不跟着变，否则会冒出关闭按钮。
      if isAside { _ = session.phase } else { view.render() }
      if panel.isVisible, !isAside { setAlpha(session.isProbing ? 0 : 1) }
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }

  // MARK: 位置

  private func place(for target: Target?) {
    // 没有可存的软件标识时，也别在同一个窗口里丢掉刚拖好的位置。
    if let target, target == self.target, anchor != .zero { return }
    self.target = target
    let window = target?.windowFrame ?? screen(for: nil)?.visibleFrame ?? .zero
    if let caret = target?.caret, target?.isCaretExact == true {
      anchor = anchor(at: caret)
    } else if let key = offsetKey(target), let saved = defaults.array(forKey: key) as? [Double], saved.count == 2 {
      anchor = CGPoint(x: window.minX + saved[0], y: window.minY + saved[1])
    } else if let caret = target?.caret {
      anchor = anchor(at: caret)
    } else {
      anchor = BarPlacement.defaultAnchor(in: window, width: BarView.width, maxBelow: BarView.maxBelow)
    }
  }

  private func anchor(at caret: CGRect) -> CGPoint {
    guard let screen = screen(for: caret.insetBy(dx: -1, dy: -1)) else { return caret.origin }
    let area = BarPlacement.area(screen: screen.frame, visible: screen.visibleFrame, window: target?.windowFrame)
    return BarPlacement.caretAnchor(
      caret, above: BarView.singleAbove, below: BarView.singleBelow, textInset: BarView.sidePadding, area: area)
  }

  private func offsetKey(_ target: Target?) -> String? {
    guard let target, target.windowFrame != nil, let id = target.bundleID else { return nil }
    return Self.offsetKey + id
  }

  /// 目标窗口所在的屏幕；不知道窗口在哪时用鼠标所在的屏幕。
  private func screen(for window: CGRect?) -> NSScreen? {
    let screens = NSScreen.screens
    if let window {
      func overlap(_ screen: NSScreen) -> CGFloat {
        let shared = screen.frame.intersection(window)
        return shared.isNull ? 0 : shared.width * shared.height
      }
      if let best = screens.max(by: { overlap($0) < overlap($1) }), overlap(best) > 0 { return best }
    }
    return screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? screens.first
  }

  private func clamped(_ point: CGPoint) -> CGPoint {
    // 拖到另一块屏幕时以浮条自己所在的屏幕为准。
    let bar = BarPlacement.frame(point, above: view.above, below: view.below, width: BarView.width)
    guard let screen = screen(for: bar) else { return point }
    let area = BarPlacement.area(screen: screen.frame, visible: screen.visibleFrame, window: target?.windowFrame)
    return BarPlacement.clamp(point, above: view.above, below: view.below, width: BarView.width, area: area)
  }

  private func position() {
    let frame = BarPlacement.frame(clamped(anchor), above: view.above, below: view.below, width: BarView.width)
    guard panel.frame != frame else { return }
    let resized = panel.frame.size != frame.size
    panel.setFrame(frame, display: true)
    if resized { panel.invalidateShadow() }
  }

  func drag(by offset: CGSize, ended: Bool) {
    let origin = dragOrigin ?? clamped(anchor)
    dragOrigin = ended ? nil : origin
    guard offset != .zero else { return }
    anchor = clamped(CGPoint(x: origin.x + offset.width, y: origin.y + offset.height))
    position()
    // 知道光标在哪时，下次还是跟着光标走，不记拖动的位置。
    guard ended, target?.isCaretExact != true, let key = offsetKey(target), let window = target?.windowFrame else { return }
    defaults.set([Double(anchor.x - window.minX), Double(anchor.y - window.minY)], forKey: key)
  }
}

/// 能接收键盘、但不激活本程序的窗口。这样隐藏后键盘自动回到原来的软件。
final class BarPanel: NSPanel {
  var onKeyChange: (() -> Void)?

  init(content: BarView) {
    super.init(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    title = "翻译浮条"
    isFloatingPanel = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    // 本程序从不激活，默认的“失活就隐藏”会让浮条永远不出现。
    hidesOnDeactivate = false
    // 点按钮、拖动时不抢键盘；否则按下的瞬间按钮就会换成别的内容，点击落空。
    becomesKeyOnlyIfNeeded = true
    isReleasedWhenClosed = false
    isRestorable = false
    animationBehavior = .none
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true

    let background = NSVisualEffectView(frame: content.frame)
    background.material = .popover
    background.blendingMode = .behindWindow
    // 本程序从不激活，跟随窗口状态会一直是失活的灰色。
    background.state = .active
    background.maskImage = Self.mask(radius: BarView.cornerRadius)
    content.frame = background.bounds
    content.autoresizingMask = [.width, .height]
    background.addSubview(content)
    contentView = background
    initialFirstResponder = content.input
  }

  /// 伸出去之前的位置。
  private var unstretched: CGRect?

  /// 底板伸到 frame 那么大，里面的内容留在屏幕上原来的位置。
  func stretch(to frame: CGRect) {
    guard frame != self.frame, let content = contentView?.subviews.first as? BarView else { return }
    unstretched = self.frame
    content.autoresizingMask = frame.maxY > self.frame.maxY ? [.width, .maxYMargin] : [.width, .minYMargin]
    let up = frame.maxY - self.frame.maxY, down = self.frame.minY - frame.minY
    setFrame(frame, display: false)
    content.stretchOutline(up: up, down: down)
    display()
    invalidateShadow()
  }

  func unstretch() {
    guard let back = unstretched, let content = contentView?.subviews.first as? BarView else { return }
    unstretched = nil
    setFrame(back, display: true)
    content.frame = contentView?.bounds ?? content.frame
    content.autoresizingMask = [.width, .height]
    content.stretchOutline()
    invalidateShadow()
  }

  /// 只留画面时为 false，保证放回屏幕上不会又拿走键盘。
  var takesKeyboard = true
  override var canBecomeKey: Bool { takesKeyboard }
  override var canBecomeMain: Bool { false }

  override func becomeKey() {
    super.becomeKey()
    onKeyChange?()
  }

  override func resignKey() {
    super.resignKey()
    onKeyChange?()
  }

  /// 窗口阴影会跟着这个形状走。
  private static func mask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}
