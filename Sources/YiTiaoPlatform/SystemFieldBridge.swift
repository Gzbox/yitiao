import AppKit
import ApplicationServices
import YiTiaoCore

/// 靠模拟 ⌘A / ⌘C / ⌘V 取字、填字。微信不开放它的输入框，只能这样做。
/// 思路参考 TypeTide（MIT），代码为重写。
public final class SystemFieldBridge: FieldBridge {
  package struct Timing {
    /// 等修饰键松开、键盘焦点回到目标软件的上限。
    package var readyLimit: Duration = .seconds(1)
    /// 一切就绪后再稳一小会儿。浮条隐藏后，系统把焦点交还给目标窗口是异步的，没有公开接口能查它何时完成。
    /// 实测微信里一点不等也没有贴丢过，留 30 毫秒余量。
    package var focusSettle: Duration = .milliseconds(30)
    package var afterSelectAll: Duration = .milliseconds(20)
    package var copyLimit: Duration = .milliseconds(1200)
    package var fillLimit: Duration = .seconds(2)
    /// 译文被取走后至少这么久才恢复剪贴板，避免慢的软件贴进旧内容。
    package var restoreDelay: Duration = .seconds(1)
    package var returnTail: Duration = .milliseconds(300)
    package var poll: Duration = .milliseconds(5)
    /// 发送前读回核对的上限。读不到就不发。
    package var verifyLimit: Duration = .milliseconds(700)
    /// 按下发送后，等目标软件把框清空。
    package var afterSend: Duration = .milliseconds(120)
    /// 确认过回车能发送的软件不用再查，早点放出用户接着打的字。
    package var afterKnownSend: Duration = .milliseconds(40)
    /// 再读一次框里还有没有字。空框复制不出东西，只能等到时间，所以要短。
    package var sentCheckLimit: Duration = .milliseconds(250)
    /// 终端里等译文出现的上限。对方正忙着输出时，画面和回话都会慢。
    package var terminalVerifyLimit: Duration = .milliseconds(1200)
    /// 看清了框里还有别的字，再确认这么久就不等了。
    package var terminalSettled: Duration = .milliseconds(150)
    /// 终端里看着字从框里消失的上限。对方忙的时候画面会慢一点。
    package var terminalSentLimit: Duration = .milliseconds(800)
    /// 发送后隔一小会儿才补打存着的字，让自动打开先准备好。
    package var beforeReplay: Duration = .milliseconds(50)
    package var afterPaste: Duration = .milliseconds(80)
    package init() {}
  }

  private let clipboard: Clipboard
  private let port: SystemPort
  private let timing: Timing
  private let turns = Turns()
  private let caretMemory = CaretMemory()
  private var askedPermission = false
  private var lastCaret: LastCaret?
  /// 从终端带进浮条的那段字，在框里原样是什么。
  private var broughtIn: String?
  /// 这一次填入看了几次终端、几次没读到，只用来记日志。
  private var looks = 0, blind = 0
  private var lastLook: TerminalInput.Around?
  /// 没认出来的输入行是什么结构，不含文字。
  private var shape: String?
  public var onSend: (() -> Void)?
  /// 已确认回车真能发送的软件。用户可能把发送键改成了 ⌘↩，那时回车只是换行。
  private var returnKnownToSend: Set<String> = []
  /// 刚替用户在这个软件里发送过，之后没有人动过它的输入框：框一定是空的，不用再全选核对。
  private var emptied: pid_t?
  /// 有人盯着输入框，一动就会来说。没人盯着时，上面的记忆不可信。
  private var isWatched = false
  private let ownPID = ProcessInfo.processInfo.processIdentifier

  public convenience init() { self.init(pasteboard: .general) }

  package init(pasteboard: NSPasteboard, port: SystemPort = .live, timing: Timing = .init(),
               accessBehavior: (() -> NSPasteboard.AccessBehavior)? = nil) {
    clipboard = Clipboard(pasteboard, accessBehavior: accessBehavior ?? { pasteboard.accessBehavior })
    self.port = port
    self.timing = timing
  }

  // MARK: 目标窗口

  public func frontmostTarget() -> Target? {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID, port.isTrusted() else { return frontmostTarget(caret: .nowhere) }
    return frontmostTarget(caret: CaretLocator.caret(in: app.processIdentifier).map { .at($0) } ?? .nowhere)
  }

  public func frontmostTarget(caret: CaretAnswer) -> Target? {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID else { return nil }
    let pid = app.processIdentifier, window = WindowLocator.frontWindowFrame(of: pid)
    var exact: CGRect?
    if case .at(let rect) = caret { exact = rect } else if TerminalInput.covers(app.bundleIdentifier) { exact = lastCaret?.caret(pid: pid, window: window) }
    if let exact, let window { lastCaret = LastCaret(pid: pid, window: window, caret: exact) }
    return Target(pid: pid, bundleID: app.bundleIdentifier, name: app.localizedName ?? "",
                  windowFrame: window, caret: exact ?? caretMemory.caret(app: app.bundleIdentifier, window: window), isCaretExact: exact != nil)
  }

  public var canFill: Bool { port.isTrusted() }

  public func watchField(_ on: Bool) {
    if !on { emptied = nil }
    isWatched = on
  }

  public func fieldTouched() { emptied = nil }

  public func checksBySelecting(in target: Target, replacingAll: Bool, erasing: Int) -> Bool {
    !TerminalInput.covers(target.bundleID) && !isKnownEmpty(target, replacingAll: replacingAll, erasing: erasing)
  }

  private func isKnownEmpty(_ target: Target, replacingAll: Bool, erasing: Int) -> Bool {
    isWatched && emptied == target.pid && !replacingAll && erasing == 0 && returnKnownToSend.contains(target.bundleID ?? "")
  }

  // MARK: 取字

  public func bringIn(from target: Target) async -> BringInResult {
    guard port.isTrusted() else { return .needsPermission }
    if TerminalInput.covers(target.bundleID) { return await bringInFromTerminal(target) }
    // 读不到剪贴板就取不到字。此时不动手，免得白白冲掉用户的剪贴板。
    guard clipboard.canRead else { return .clipboardDenied }
    await turns.enter()
    defer { turns.leave() }

    // 先存剪贴板再查焦点：存的时候系统可能弹窗询问，焦点会变。
    // 读不到就别往下做：复制会冲掉用户的内容，而且还不回去。
    guard let original = clipboard.borrow() else { return .clipboardDenied }
    defer { clipboard.settle() }
    switch await waitUntilReady(target, limit: timing.readyLimit) {
    case .changed: return .targetChanged
    case .timedOut: return .nothing
    case .ready: break
    }
    guard send(.selectAll, to: target) else { return .targetChanged }
    await pause(timing.afterSelectAll)
    let before = clipboard.changeCount
    guard send(.copy, to: target) else { return .targetChanged }
    // 没取到文字时，用户的草稿还全选着，接着打字或填入会整段盖掉，必须取消全选。
    var keepSelection = false
    defer { if !keepSelection { _ = send(.moveRight, to: target) } }
    guard await clipboard.waitForCopy(after: before, limit: timing.copyLimit, poll: timing.poll) else {
      return isFront(target) ? .nothing : .targetChanged
    }
    let copied = clipboard.readCopied()
    clipboard.owe(original, restoreAt: .now)
    guard isFront(target) else { return .targetChanged }
    switch copied {
    case .text(let text): keepSelection = true; return .text(text)
    case .attachments(let text): keepSelection = true; return .hasAttachments(text)
    case .nothing: return .nothing
    }
  }

  /// 在终端里全选，取到的是整屏历史，所以直接看提示符后面有什么。框里的字不动，等填入时再清。
  private func bringInFromTerminal(_ target: Target) async -> BringInResult {
    guard let around = await look(at: target, reach: 4000) else { return .unrecognized }
    guard isFront(target) || port.frontmostPID() == ownPID else { return .targetChanged }
    broughtIn = TerminalInput.raw(in: around)
    return switch TerminalInput.draft(in: around) {
    case .text(let text): .text(text)
    case .empty: .empty
    case .hasAttachments: .hasAttachments(nil)
    case .unknown: .unrecognized
    }
  }

  /// 清掉带进浮条的那段字。先确认框里还是它，再一行一行删，每次都看着字真的少了。
  private func clearTerminal(_ target: Target) async -> Bool {
    let deadline = ContinuousClock.now + timing.terminalVerifyLimit
    guard broughtIn != nil, var now = await look(at: target, reach: 4000) else { return false }
    while TerminalInput.raw(in: now) == broughtIn {
      guard case .text = TerminalInput.draft(in: now) else { return TerminalInput.draft(in: now) == .empty }
      guard send(.clearLine, to: target) else { return false }
      repeat {
        guard isFront(target), ContinuousClock.now < deadline else { return false }
        await pause(timing.poll)
        if let next = await look(at: target, reach: 4000) { now = next }
      } while TerminalInput.raw(in: now) == broughtIn
      // 删到一半没成的话，再按一次回车可以接着删。
      broughtIn = TerminalInput.raw(in: now)
    }
    return false
  }

  public func collapseSelection(in target: Target) async {
    guard port.isTrusted(), !TerminalInput.covers(target.bundleID) else { return }
    await turns.enter()
    defer { turns.leave() }
    switch await waitUntilReady(target, limit: timing.readyLimit) {
    case .changed: return
    // 浮条又占着键盘时也试一次：按键只发给目标进程，不会落到浮条里。
    case .timedOut: guard port.heldModifiers().isEmpty else { return }
    case .ready: break
    }
    _ = send(.moveRight, to: target)
  }

  // MARK: 填字

  /// 返回 .filled 只说明有程序来取过译文。系统不告诉我们是谁取的：剪贴板管理器、微信输入法的剪贴板功能
  /// 如果恰好在 ⌘V 之后、目标软件之前来取，会误判为成功。为减少误判：译文在按 ⌘V 的同一刻才放上去，
  /// 带“勿记录”标记，且不同步到其他设备。剩下的误判靠“↑ 找回上一次”兜底。
  ///
  /// sending 为 true 时，只有确定框里就是这句译文才按发送：框里原来有草稿、用户切了聊天、软件改了文字，都不会发。
  /// 三种确定的办法：终端直接看光标前的字；刚发送过、没人动过的框一定是空的；其余的全选、复制出来核对。
  public func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult {
    let start = ContinuousClock.now
    looks = 0; blind = 0; lastLook = nil; shape = nil
    let result = await deliver(text, into: target, replacingAll: replacingAll, erasing: erasing, sending: sending, reviewed: reviewed)
    if sending || result != .filled {
      port.note("\(result) \(target.bundleID ?? "?") 用时 \(start.duration(to: .now)) 译文 \(text.count) 字 \(text.count(where: \.isNewline) + 1) 行 看了 \(looks) 次 没读到 \(blind) 次\(shape.map { " 输入行 \($0)" } ?? "")")
    }
    return result
  }

  private func deliver(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult {
    let mode: ReturnMode = sending ? .holdTyping : reviewed ? .queue : .swallow
    let isTerminal = TerminalInput.covers(target.bundleID)
    let blockLimit = sending ? blockLimit + .milliseconds(isTerminal ? 2300 : 1500) : blockLimit
    guard port.isTrusted() else { return .needsPermission }
    // 拦不住回车就不填，否则连按两次回车时，第二下会赶在译文之前把旧草稿发出去。
    guard var returns = port.blockReturns(blockLimit, mode) else { return .needsPermission }
    var tail = Duration.zero
    var sent = false, filled = false
    let skipsCheck = isKnownEmpty(target, replacingAll: replacingAll, erasing: erasing)
    // 往框里放过字又没发出去，就不再是空的。
    defer { if !sent { emptied = nil } }
    defer {
      if sent { replayTyping(returns) } else if filled, mode == .queue { passReturn(returns, to: target) } else { returns.release(after: tail) }
    }
    await turns.enter()
    defer { turns.leave() }

    var start = ContinuousClock.now
    let original = clipboard.borrow()
    if start.duration(to: .now) > .milliseconds(300) {
      // 存剪贴板时被系统询问卡住过，这段时间不算在 2 秒里。
      returns.release(after: .zero)
      guard let again = port.blockReturns(blockLimit, mode) else { clipboard.settle(); return .needsPermission }
      returns = again
      start = .now
    }
    let deadline = start + timing.fillLimit

    switch await waitUntilReady(target, limit: min(timing.readyLimit, timing.fillLimit)) {
    case .changed: clipboard.settle(); return .targetChanged
    case .timedOut: clipboard.settle(); tail = timing.returnTail; return .notConsumed
    case .ready: break
    }
    if replacingAll, isTerminal {
      guard await clearTerminal(target) else {
        clipboard.settle()
        tail = timing.returnTail
        return isFront(target) ? .notConsumed : .targetChanged
      }
    } else if replacingAll {
      guard send(.selectAll, to: target) else { clipboard.settle(); return .targetChanged }
      await pause(timing.afterSelectAll)
    } else if erasing > 0 {
      for _ in 0..<erasing { guard send(.deleteBackward, to: target) else { clipboard.settle(); return .targetChanged } }
      await pause(timing.afterSelectAll)
    }
    // 长文会被折叠成一个标记。先看一眼框里原来有没有，才分得清哪个是这句的。
    let collapses = sending && isTerminal && (text.count > 400 || text.contains(where: \.isNewline))
      ? await !TerminalInput.endsCollapsed(look(at: target, reach: 400)) : false
    guard isFront(target) else { clipboard.settle(); return .targetChanged }

    // 从放上译文到按下 ⌘V 之间不能有等待，否则别的程序有机会先来取。
    let offer = clipboard.offer(text)
    guard send(.paste, to: target) else {
      clipboard.owe(original, restoreAt: .now)
      clipboard.settle()
      return .targetChanged
    }
    var left = false
    while !offer.isTaken {
      if !left, !isFront(target) {
        // 用户已经去了别的软件，不能再吞他在那边按的回车。
        left = true
        returns.release(after: .zero)
      }
      if ContinuousClock.now >= deadline {
        // 不恢复旧剪贴板：目标软件可能稍后才处理 ⌘V，恢复了就会贴进旧内容。
        clipboard.forget()
        // 浮条拿回键盘前有一小段空档，多拦一会儿，免得连按的回车把草稿发出去。
        if !left { tail = timing.returnTail }
        return left ? .targetChanged : .notConsumed
      }
      await pause(timing.poll)
    }
    var outcome = FillResult.filled
    if sending {
      if left { outcome = .filledNotSent(.leftApp) }
      else if isTerminal { outcome = await sendInTerminal(text, in: target, collapses: collapses) }
      else { outcome = await verifyAndSend(text, in: target, skipsCheck: skipsCheck && emptied == target.pid) }
      sent = outcome == .sent
    }
    // 从被取走时算起：有的软件一次粘贴会读好几遍，太早恢复会贴进用户之前复制的内容。
    clipboard.owe(original, restoreAt: .now + timing.restoreDelay)
    clipboard.settle()
    if !left { tail = timing.returnTail; filled = true }
    return outcome
  }

  private func verifyAndSend(_ text: String, in target: Target, skipsCheck: Bool) async -> FillResult {
    if skipsCheck {
      // 目标软件按先后处理 ⌘V 和回车，不用等它画出来。
      guard pressSend(in: target) else { return .filledNotSent(.leftApp) }
      await pause(timing.afterKnownSend)
      return .sent
    }
    guard clipboard.canRead, let found = await readBack(from: target, expecting: text, limit: timing.verifyLimit) else {
      return .filledNotSent(isFront(target) ? .cannotCheck : .leftApp)
    }
    let isOnlyThis = found == Self.comparable(text)
    guard send(.moveRight, to: target) else { return .filledNotSent(.leftApp) }
    guard isOnlyThis else { return .filledNotSent(found.contains(Self.comparable(text)) ? .otherText : .cannotCheck) }
    guard pressSend(in: target) else { return .filledNotSent(.leftApp) }
    let id = target.bundleID ?? ""
    let isKnown = returnKnownToSend.contains(id)
    await pause(isKnown ? timing.afterKnownSend : timing.afterSend)
    guard !isKnown else { return .sent }
    if let left = await readBack(from: target, expecting: text, limit: timing.sentCheckLimit) {
      _ = send(.moveRight, to: target)
      if left == Self.comparable(text) { return .filledNotSent(.notAccepted) }
    }
    returnKnownToSend.insert(id)
    return .sent
  }

  /// 从这一刻起框就算空了；之后谁动过它，fieldTouched 会来说。
  private func pressSend(in target: Target) -> Bool {
    guard send(.send, to: target) else { return false }
    emptied = target.pid
    onSend?()
    return true
  }

  private func look(at target: Target, reach: Int) async -> TerminalInput.Around? {
    looks += 1
    let around = await port.terminalText(target.pid, reach)
    if around == nil { blind += 1 }
    lastLook = around
    return around
  }

  /// 等译文出现在输入框里，按回车，再看着它消失。
  private func sendInTerminal(_ text: String, in target: Target, collapses: Bool) async -> FillResult {
    func check() async -> TerminalInput.Check {
      TerminalInput.check(text, await look(at: target, reach: text.utf16.count * 2 + 1000), collapses: collapses)
    }
    let deadline = ContinuousClock.now + timing.terminalVerifyLimit
    var seen = await check(), since = ContinuousClock.now
    while seen != .onlyThis {
      guard isFront(target) else { return .filledNotSent(.leftApp) }
      let now = ContinuousClock.now, isSure = [.otherText, .notDialog, .multipleChoice].contains(seen)
      if now >= deadline || isSure && since.duration(to: now) >= timing.terminalSettled {
        shape = lastLook.map(TerminalInput.shape)
        let why: NotSent = switch seen { case .otherText: .otherText; case .notDialog: .notDialog; case .multipleChoice: .multipleChoice; default: .cannotCheck }
        return .filledNotSent(why)
      }
      await pause(timing.poll)
      let next = await check()
      if next != seen { seen = next; since = .now }
    }
    guard pressSend(in: target) else { return .filledNotSent(.leftApp) }
    let limit = ContinuousClock.now + timing.terminalSentLimit
    while await check() == .onlyThis {
      guard isFront(target), ContinuousClock.now < limit else { return .filledNotSent(.notAccepted) }
      await pause(timing.poll)
    }
    return .sent
  }

  /// 框里现在的全部文字。读不到、有图片或文件时返回 nil。读完保持全选。
  private func readBack(from target: Target, expecting text: String, limit: Duration) async -> String? {
    let wanted = Self.comparable(text)
    guard send(.selectAll, to: target) else { return nil }
    await pause(timing.afterSelectAll)
    let before = clipboard.changeCount
    guard send(.copy, to: target),
          await clipboard.waitForCopy(after: before, limit: limit, poll: timing.poll, isExpected: { Self.comparable($0) == wanted }),
          case .text(let found) = clipboard.readCopied() else {
      // 不留着全选，否则用户接着打字会整段盖掉。
      _ = send(.moveRight, to: target)
      return nil
    }
    return Self.comparable(found)
  }

  /// 换行和空格的写法各软件不同，其余必须一字不差。
  private static func comparable(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\u{A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 存着的字等浮条收尾后再补打。自动打开开着时，它们会像刚打的一样叫出浮条；否则落进聊天框，和不用译条时一样。
  private func replayTyping(_ returns: ReturnBlocking) {
    Task {
      await pause(timing.beforeReplay)
      returns.replay()
    }
  }

  /// 译文已经被取走，再等目标软件把它放进框里，然后补上用户紧接着按的那次回车。
  private func passReturn(_ returns: ReturnBlocking, to target: Target) {
    Task {
      await pause(timing.afterPaste)
      // 用户已经去了别处，这次回车不能落到那边。
      if isFront(target), !port.hasOwnKeyWindow() { returns.replay() } else { returns.release(after: .zero) }
    }
  }

  // MARK: 其他

  public func copy(_ text: String) { clipboard.copy(text) }

  /// 退出前调用：欠用户的剪贴板内容马上归还。
  public func finish() { clipboard.restoreNow() }

  public func openPermissionSettings() {
    // 只有主动申请过，译条才会出现在系统设置的列表里。常量在 Swift 6 下不能直接引用，这里写它的值。
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    // 第一次系统弹窗里自带“打开系统设置”，不用再开一遍。
    defer { askedPermission = true }
    guard askedPermission else { return }
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
    NSWorkspace.shared.open(url)
  }

  // MARK: 内部

  /// 正常都由 fill 主动放开；这是主线程卡死时的兜底，略长一点，免得刚超时、浮条还没出来就漏掉一次回车。
  private var blockLimit: Duration { timing.fillLimit + .milliseconds(100) }

  private enum Readiness { case ready, changed, timedOut }

  /// 等到：前台是目标软件、浮条已放开键盘、用户松开了修饰键，并且稳定了一小会儿。
  private func waitUntilReady(_ target: Target, limit: Duration) async -> Readiness {
    let deadline = ContinuousClock.now + limit
    var calmSince: ContinuousClock.Instant?
    var handedBack = false
    while true {
      let front = port.frontmostPID(), now = ContinuousClock.now
      if let front, front != target.pid, front != ownPID { return .changed }
      let barHasKeyboard = port.hasOwnKeyWindow()
      if front == target.pid, !barHasKeyboard, port.heldModifiers().isEmpty {
        let since = calmSince ?? now
        calmSince = since
        if since.duration(to: now) >= timing.focusSettle { return .ready }
      } else {
        calmSince = nil
        if front == ownPID, !barHasKeyboard, !handedBack {
          // 系统的剪贴板询问会把本程序推到前台，答完要主动让回去。
          handedBack = true
          port.activate(target.pid)
        }
      }
      if now >= deadline { return .timedOut }
      await pause(timing.poll)
    }
  }

  private func isFront(_ target: Target) -> Bool { port.frontmostPID() == target.pid }

  private func send(_ stroke: Stroke, to target: Target) -> Bool {
    isFront(target) && port.press(stroke, target.pid)
  }
}

/// 终端忙的时候答不上光标在哪。它的输入框总在差不多的位置，用上次的，浮条才不会忽然跳到别处。
package struct LastCaret {
  package var pid: pid_t, window: CGRect, caret: CGRect
  package init(pid: pid_t, window: CGRect, caret: CGRect) { self.pid = pid; self.window = window; self.caret = caret }

  /// 窗口挪了就跟着挪；换了大小，位置就不可信了。
  package func caret(pid: pid_t, window: CGRect?) -> CGRect? {
    guard pid == self.pid, let window, window.size == self.window.size else { return nil }
    return caret.offsetBy(dx: window.minX - self.window.minX, dy: window.minY - self.window.minY)
  }
}

/// 不响应取消的等待。按键已经发出去了就要走完收尾；而且被取消的 Task.sleep 会立刻返回，轮询会变成空转。
func pause(_ duration: Duration) async {
  await withCheckedContinuation { done in
    let (seconds, atto) = duration.components
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds) + Double(atto) / 1e18) { done.resume() }
  }
}

/// 取字、填字、取消全选共用一个剪贴板和一个焦点，必须排队。
private final class Turns {
  private var busy = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  func enter() async {
    if !busy { busy = true; return }
    await withCheckedContinuation { waiting.append($0) }
  }
  func leave() {
    if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
  }
}
