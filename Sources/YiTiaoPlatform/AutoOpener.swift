import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import YiTiaoCore

/// 在用户指定的软件里，一开始打字就叫出浮条。
public final class AutoOpener: NSObject {
  private let session: BarSession
  private var gate: AutoOpenGate { session.autoOpen }
  private var tap: TypingTap?
  private var clicks: Any?
  private var frontApp: NSRunningApplication?
  private let ownPID = ProcessInfo.processInfo.processIdentifier

  public init(session: BarSession) { self.session = session }

  public func start() {
    frontApp = NSWorkspace.shared.frontmostApplication
    gate.currentApp = frontApp?.bundleIdentifier
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(inputSourceChanged),
      name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
    observe()
  }

  public func stop() { tap?.stop(); tap = nil }

  private func observe() {
    withObservationTracking { refresh() } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }

  @objc private func appActivated(_ notification: Notification) {
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    if app?.processIdentifier != frontApp?.processIdentifier { gate.leftApp(frontApp?.bundleIdentifier) }
    frontApp = app
    // 打开自己的设置窗口时，状态图标仍显示刚才那个软件的状态。
    if app?.processIdentifier != ownPID { gate.currentApp = app?.bundleIdentifier }
    refresh()
  }

  @objc private func inputSourceChanged() { refresh() }

  /// 只在指定软件位于最前时才监听按键，别处完全不参与。
  private func refresh() {
    let id = frontApp?.bundleIdentifier
    let isClosed = session.phase == .closed, isArmed = gate.isArmed(id)
    guard gate.covers(id), frontApp?.processIdentifier != ownPID, AXIsProcessTrusted() else {
      stop()
      if let clicks { NSEvent.removeMonitor(clicks) }
      clicks = nil
      return
    }
    if tap == nil { tap = TypingTap { [weak self] in self?.handle($0) } }
    if clicks == nil {
      clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
        MainActor.assumeIsolated { self?.clicked() }
      }
    }
    tap?.arm(isClosed && isArmed && !Self.typesEnglish())
  }

  private func handle(_ event: TypingTap.Event) {
    let id = frontApp?.bundleIdentifier
    switch event {
    case .started: Task { await open() }
    // 键盘在浮条上时，回车是给浮条的。
    case .returned: if !session.hasKeyboard { gate.returnPressed(id) }
    case .search: if !session.hasKeyboard { gate.searchStarted() }
    case .escaped: if !session.hasKeyboard { gate.searchEnded() }
    }
  }

  private func open() async {
    guard let tap else { return }
    // 无论开没开成，存着的字都要放出去：开成了进浮条，没开成回到原来的地方。
    defer { tap.release(); refresh() }
    guard session.phase == .closed, let app = NSWorkspace.shared.frontmostApplication, gate.isArmed(app.bundleIdentifier),
          Self.mayBeTyping(in: app.processIdentifier) else { return }
    session.openAutomatically()
    let deadline = ContinuousClock.now + .milliseconds(300)
    while NSApp.keyWindow == nil, ContinuousClock.now < deadline { await pause(.milliseconds(5)) }
    guard NSApp.keyWindow != nil else { session.close(); return }
    // 键盘交接是异步的，没有公开接口能查何时完成。太早补打，头一个字母会落进聊天框。
    await pause(.milliseconds(40))
  }

  private func clicked() {
    guard let app = frontApp else { return }
    gate.clicked(inSearch: app.bundleIdentifier == "com.tencent.xinWeChat" && Self.isWeChatSearch(NSEvent.mouseLocation, app.processIdentifier))
  }

  /// 微信不对外说明哪个框有光标，只能看点在哪。搜索框在窗口左上角。
  private static func isWeChatSearch(_ point: CGPoint, _ pid: pid_t) -> Bool {
    WindowLocator.frontWindowFrame(of: pid).map { inWeChatSearch(point, window: $0) } ?? false
  }

  package static func inWeChatSearch(_ point: CGPoint, window: CGRect) -> Bool {
    window.contains(point) && window.maxY - point.y < 70 && point.x - window.minX < 360
  }

  /// 能确定光标不在普通输入框里时才不打开。微信什么都不说，当作可以。
  private static func mayBeTyping(in pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return true }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.1)
    func string(_ name: String) -> String? {
      var value: CFTypeRef?
      return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value as? String : nil
    }
    return allows(role: string(kAXRoleAttribute), subrole: string(kAXSubroleAttribute))
  }

  package static func allows(role: String?, subrole: String?) -> Bool {
    if subrole == kAXSearchFieldSubrole as String || subrole == kAXSecureTextFieldSubrole as String { return false }
    let notText = [
      kAXButtonRole, kAXTableRole, kAXOutlineRole, kAXListRole, kAXRowRole, kAXCellRole, kAXCheckBoxRole, kAXRadioButtonRole,
      kAXSliderRole, kAXPopUpButtonRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole, kAXImageRole, kAXBrowserRole,
    ] as [String]
    return role.map { !notText.contains($0) } ?? true
  }

  /// 正用着英文键盘布局，说明用户就想直接打外文。
  private static func typesEnglish() -> Bool {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
    return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() == kTISTypeKeyboardLayout
  }
}
