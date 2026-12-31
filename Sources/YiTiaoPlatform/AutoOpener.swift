import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import os
import YiTiaoCore

/// 在用户指定的软件里，一开始打字就叫出浮条。
public final class AutoOpener: NSObject {
  private let session: BarSession
  private var gate: AutoOpenGate { session.autoOpen }
  private var tap: TypingTap?
  private var clicks: Any?
  private var frontApp: NSRunningApplication?
  private let caretMemory = CaretMemory()
  private var isHandingBack = false
  private var lastPhase = BarSession.Phase.closed
  private var learnedAt = ContinuousClock.now - .seconds(60)
  private let ownPID = ProcessInfo.processInfo.processIdentifier
  /// 问光标在哪最多等这么久。平时十几毫秒就答上了。
  private static let lookLimit: Duration = .milliseconds(90)
  /// 只记用时和结果，不记打了什么。
  private static let log = Logger(subsystem: "local.yitiao.app", category: "open")
  /// 这一次打开从什么时候按下字母算起。看清是不是拼音后清掉。
  private var pressedAt: ContinuousClock.Instant?

  /// 软件标识怎么取。测试窗口没有标识，由测试给一个。
  private let identify: (NSRunningApplication) -> String?

  public init(session: BarSession, identify: @escaping (NSRunningApplication) -> String? = { $0.bundleIdentifier }) {
    self.session = session; self.identify = identify
  }

  public func start() {
    HeldKeys.liftLeftovers()
    frontApp = NSWorkspace.shared.frontmostApplication
    gate.currentApp = frontApp.flatMap(identify)
    gate.inputSourceChanged(to: Self.inputSource())
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appQuit), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(inputSourceChanged),
      name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
    session.onTypesEnglish = { [weak self] in self?.handBack() }
    session.onProbeRetry = { [weak self] in self?.retry(after: $0) }
    session.onFilled = { [weak self] in self?.tap?.filled() }
    observe()
  }

  /// 用户刚允许或收回了权限。
  public func permissionChanged() { refresh() }

  public func stop() { tap?.stop(); tap = nil }

  private func observe() {
    withObservationTracking { refresh() } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }

  @objc private func appActivated(_ notification: Notification) {
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    if app?.processIdentifier != frontApp?.processIdentifier { gate.leftApp(); tap?.moved(); session.fieldTouched() }
    frontApp = app
    // 打开自己的设置窗口时，状态图标仍显示刚才那个软件的状态。
    if app?.processIdentifier != ownPID { gate.currentApp = app.flatMap(identify) }
    refresh()
  }

  @objc private func appQuit(_ notification: Notification) {
    gate.quit((notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).flatMap(identify))
  }

  @objc private func inputSourceChanged() { gate.inputSourceChanged(to: Self.inputSource()); tap?.moved(); refresh() }

  /// 只在指定软件位于最前时才监听按键，别处完全不参与。
  private func refresh() {
    let id = frontApp.flatMap(identify)
    let isClosed = session.phase == .closed, isArmed = gate.isArmed(id), isProbing = session.isProbing
    guard gate.covers(id), frontApp?.processIdentifier != ownPID, AXIsProcessTrusted() else {
      stop()
      if let clicks { NSEvent.removeMonitor(clicks) }
      clicks = nil
      session.watchField(false)
      return
    }
    if tap == nil { tap = TypingTap { [weak self] in self?.handle($0) } }
    if clicks == nil {
      clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        let isLeft = event.type == .leftMouseDown
        MainActor.assumeIsolated {
          self?.session.fieldTouched()
          if isLeft { self?.clicked() }
        }
      }
    }
    session.watchField(tap != nil && clicks != nil)
    if !isClosed, !isProbing { tap?.settle(); note("看清是拼音") }
    // 没打完就关了浮条，那几个字母不会留在原来的软件里。
    if isClosed, lastPhase == .editing || lastPhase == .detached { tap?.moved() }
    lastPhase = session.phase
    tap?.arm(isClosed && isArmed && !isHandingBack && !Self.typesEnglish())
  }

  private func handle(_ event: TypingTap.Event) {
    // 键盘不在浮条上，按键就落进了原来的输入框。单独一下回车不会添字，不算。
    if !session.hasKeyboard, [.letterPassed, .keyPassed, .search, .escaped].contains(event) { session.fieldTouched() }
    switch event {
    case .keyPassed: break
    case .started(let letter, let digits, let followsFill, let at):
      pressedAt = at
      Task { await open(with: letter, after: digits, followsFill: followsFill) }
    // 键盘在浮条上时，切换的是浮条自己那份中英文状态。
    case .modeToggled:
      if !session.hasKeyboard { gate.toggledMode(in: frontApp.flatMap(identify)) }
      refresh()
    case .capsToggled: if !session.hasKeyboard { gate.inputModeChanged() }
    case .letterPassed: watchCandidates()
    // 键盘在浮条上时，回车是给浮条的。
    case .returned, .escaped: if !session.hasKeyboard { gate.searchEnded() }
    case .search: if !session.hasKeyboard { gate.searchStarted() }
    }
  }

  /// 字母没经过输入法：收回来，等输入法接上浮条再打一遍。
  private func retry(after wait: Duration) {
    guard let tap else { return }
    tap.reclaim(goingBack: false)
    Task {
      await pause(wait)
      session.retryProbe()
      tap.release()
    }
  }

  /// 打的是英文：浮条没露过面，等键盘回到原来的软件，把字母原样放回去。
  private func handBack() {
    guard let tap else { return }
    note("输入法在英文，字还回去")
    tap.reclaim(goingBack: true)
    session.fieldTouched()
    gate.startedEnglish()
    isHandingBack = true
    Task {
      let deadline = ContinuousClock.now + .milliseconds(300)
      while NSApp.keyWindow != nil, ContinuousClock.now < deadline { await pause(.milliseconds(5)) }
      await pause(.milliseconds(60))
      tap.release()
      isHandingBack = false
      refresh()
    }
  }

  /// 用户直接在原来的软件里打字时，看一眼输入法的候选窗：出来了就说明在打中文，位置也说明了光标在哪。
  private func watchCandidates() {
    guard session.phase == .closed, let app = frontApp, let id = identify(app),
          // 位置不会老变，不用每个字母都查。
          learnedAt.duration(to: .now) > (gate.isEnglish(id) ? .milliseconds(300) : .seconds(2)) else { return }
    learnedAt = .now
    let toggles = gate.toggles
    Task {
      await pause(.milliseconds(120))
      guard session.phase == .closed, app.processIdentifier == frontApp?.processIdentifier, let candidates = CaretMemory.candidateWindow() else { return }
      // 之前当成了英文状态，猜错了。这个词打完，下个词就会出来。
      gate.sawCandidates(in: id, typedAt: toggles)
      guard CaretLocator.caret(in: app.processIdentifier) == nil, let window = WindowLocator.frontWindowFrame(of: app.processIdentifier) else { return }
      caretMemory.learn(candidates: candidates, window: window, app: id)
    }
  }

  private func note(_ what: String) {
    guard let pressedAt else { return }
    self.pressedAt = nil
    let app = frontApp.flatMap(identify) ?? "?"
    Self.log.notice("\(what, privacy: .public) \(app, privacy: .public) 按键后 \(pressedAt.duration(to: .now), privacy: .public)")
  }

  private func open(with letter: String, after digits: String, followsFill: Bool) async {
    guard let tap else { return }
    // 无论开没开成，存着的字都要放出去：开成了进浮条，没开成回到原来的地方。
    // 键盘到了浮条约 0.23 秒后，输入法才收到“旧输入框停用”，会把候选窗关掉，要再来一个字母才重新出来。
    // 要是那时词已经打完，按空格上屏的就是原样字母。所以最后一个字母等它过去再放。
    var isOpen = false
    defer { if isOpen { tap.release(keepingLastFor: .milliseconds(270)) } else { pressedAt = nil; session.fieldTouched(); tap.release() }; refresh() }
    guard session.phase == .closed, let app = NSWorkspace.shared.frontmostApplication, gate.isArmed(identify(app)) else { return }
    let look = await CaretLocator.look(in: app.processIdentifier, within: Self.lookLimit)
    // 问的这一会儿，用户可能去了别处。
    guard session.phase == .closed, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
          look.map({ Self.allows(role: $0.role, subrole: $0.subrole) }) ?? true else { return }
    let caret: CaretAnswer = look.map { $0.caret.map { .at($0) } ?? .nowhere } ?? .noAnswer
    session.openAutomatically(after: digits, followsFill: followsFill, letter: letter, caret: caret)
    let shown = pressedAt?.duration(to: .now)
    let deadline = ContinuousClock.now + .milliseconds(300)
    while NSApp.keyWindow == nil, ContinuousClock.now < deadline { await pause(.milliseconds(5)) }
    let hasKeyboard = NSApp.keyWindow != nil
    if let shown {
      Self.log.notice("打开 \(self.identify(app) ?? "?", privacy: .public) 按键后 \(shown, privacy: .public)\(self.session.isHidden ? "（先藏着）" : "", privacy: .public) 光标\(look == nil ? "没答上" : look?.caret == nil ? "问不到" : "问到了", privacy: .public) \(hasKeyboard ? "" : "没拿到键盘", privacy: .public)")
    }
    guard hasKeyboard else { session.close(); return }
    // 键盘交接是异步的，没有公开接口能查何时完成。太早补打，头一个字母会落进聊天框。
    await pause(.milliseconds(40))
    isOpen = true
  }

  private func clicked() {
    guard let app = frontApp else { return }
    tap?.moved()
    guard app.bundleIdentifier == "com.tencent.xinWeChat", let window = WindowLocator.frontWindowFrame(of: app.processIdentifier) else {
      gate.clicked(inSearch: false)
      return
    }
    let point = NSEvent.mouseLocation
    gate.clicked(inSearch: Self.inWeChatSearch(point, window: window))
    // 点了左边的会话列表，多半换了聊天。
    if window.width >= 700, window.contains(point), point.x - window.minX < 320 { session.forgetDraft() }
  }

  /// 微信不对外说明哪个框有光标，只能看点在哪。搜索框在窗口左上角。
  package static func inWeChatSearch(_ point: CGPoint, window: CGRect) -> Bool {
    window.contains(point) && window.maxY - point.y < 70 && point.x - window.minX < 360
  }

  /// 能确定光标不在普通输入框里时才不打开。微信什么都不说，当作可以。
  package static func allows(role: String?, subrole: String?) -> Bool {
    if subrole == kAXSearchFieldSubrole as String || subrole == kAXSecureTextFieldSubrole as String { return false }
    let notText = [
      kAXButtonRole, kAXTableRole, kAXOutlineRole, kAXListRole, kAXRowRole, kAXCellRole, kAXCheckBoxRole, kAXRadioButtonRole,
      kAXSliderRole, kAXPopUpButtonRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole, kAXImageRole, kAXBrowserRole,
    ] as [String]
    return role.map { !notText.contains($0) } ?? true
  }

  private static func inputSource() -> String? {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
    return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
  }

  /// 正用着英文键盘布局，说明用户就想直接打外文。
  private static func typesEnglish() -> Bool {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
    return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() == kTISTypeKeyboardLayout
  }
}
