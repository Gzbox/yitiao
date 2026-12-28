import AppKit
import ApplicationServices
import YiTiaoCore
import YiTiaoPlatform

enum Scenario: String, CaseIterable {
  case empty, replace, doubleReturn = "double-return", fillThenReturn = "fill-then-return", focusLost = "focus-lost", imageClipboard = "image-clipboard", bringIn = "bring-in"
}

/// 用真按键、真剪贴板反复测试。目标窗口在子进程里，因为 frontmostTarget 会排除本程序自己。
final class Runner {
  private struct Tally { var passed = 0; var failures: [String] = []; var times: [Int] = [] }
  /// 一轮测试没达到预期。
  private struct Mismatch: Error { var text: String }
  private struct Interrupted: Error {}

  private let count: Int
  private let scenarios: [Scenario]
  private let pasteboard = NSPasteboard.general
  private let bar = MiniBar()
  private var target: Helper!
  private var decoy: Helper?
  private var bridge: SystemFieldBridge!
  private var interruption: String?
  /// 开始发按键之后，前台只允许是这几个进程。
  private var allowed: Set<pid_t> = []
  private var leakedReturns = 0
  private var observer: NSObjectProtocol?
  private var interruptSignal: DispatchSourceSignal?

  private static let marker = NSPasteboard.PasteboardType("local.yitiao.harness")

  init(count: Int, scenarios: [Scenario]) { self.count = count; self.scenarios = scenarios }

  private lazy var watch = KeyWatch()

  func run() async -> Int32 {
    guard AXIsProcessTrusted() else {
      print("""
        没有辅助功能权限，没法模拟按键。
        到“系统设置 › 隐私与安全性 › 辅助功能”里打开运行本程序的终端，再重跑。
        """)
      return 2
    }
    do {
      target = try Helper(title: "填入测试窗口")
      if scenarios.contains(.focusLost) { decoy = try Helper(title: "旁边的窗口") }
    } catch { print("测试窗口没启动：\(error)"); return 2 }
    defer { target.stop(); decoy?.stop() }
    _ = watch

    print("接下来会模拟按键并临时占用剪贴板。运行期间请不要操作电脑；要中止就切到别的软件，或按 Ctrl-C。")
    guard await waitForTargetWindow() else { print("30 秒内没等到测试窗口到最前面，没有发送任何按键。"); return 2 }

    let users = ClipboardSnapshot.take(from: pasteboard)
    if users == nil { print("读不到现有剪贴板，结束后没法还原。请先允许终端访问剪贴板。"); return 2 }
    allowed = [target.pid, ProcessInfo.processInfo.processIdentifier]
    if let decoy { allowed.insert(decoy.pid) }
    watchForInterruption()
    makeBridge()

    let locating = await checkFrontmostTarget()
    var results: [(Scenario, Tally)] = []
    for scenario in scenarios where interruption == nil {
      results.append((scenario, await run(scenario)))
    }
    await sleep(1300) // 等 bridge 的恢复跑完，再放回用户的内容。
    giveBack(users)
    return report(results, locating)
  }

  /// 识别前台窗口和坐标换算，和窗口自己报的位置核对。
  private func checkFrontmostTarget() async -> [String] {
    let seen = bridge.frontmostTarget(), real = try? await target.ask(.init(name: .state)).frame
    if seen?.pid == target.pid, seen?.windowFrame == real { return [] }
    return ["识别前台窗口：得到 \(String(describing: seen))，窗口自己报的位置是 \(String(describing: real))"]
  }

  // MARK: 安全检查

  private func waitForTargetWindow() async -> Bool {
    _ = try? await target.ask(.init(name: .activate))
    for round in 0..<300 {
      if isUnattended, round == 5 { makeFrontmost(target.pid) }
      if frontPID() == target.pid, (try? await target.ask(.init(name: .state)))?.isKey == true { return true }
      if round == 20 { print("请点一下“填入测试窗口”，让它到最前面。") }
      await sleep(100)
    }
    return false
  }

  private func watchForInterruption() {
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.checkFront() }
      }
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.interrupt("按了 Ctrl-C") } }
    source.resume()
    interruptSignal = source
  }

  private func frontPID() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

  private func checkFront() {
    if someoneIsHere() { interrupt("有人在用电脑"); return }
    guard let front = NSWorkspace.shared.frontmostApplication, !allowed.contains(front.processIdentifier) else { return }
    interrupt("前台变成了“\(front.localizedName ?? "未知")”")
  }

  private func interrupt(_ reason: String) {
    guard interruption == nil else { return }
    interruption = reason
    print("\n被打断：\(reason)。已停止发送按键。")
  }

  /// 发任何按键之前都要过这一关。
  private func maySend() -> Bool {
    checkFront()
    return interruption == nil && frontPID() == target.pid
  }

  private func makeBridge() {
    var port = SystemPort.live
    let press = port.press
    port.press = { [unowned self] stroke, pid in
      guard maySend(), pid == target.pid else { return false }
      return press(stroke, pid)
    }
    bridge = SystemFieldBridge(pasteboard: pasteboard, port: port)
  }

  /// 剪贴板里还是测试放的东西才换回去；用户中途复制了新的就留着。
  private func giveBack(_ users: ClipboardSnapshot?) {
    let types = pasteboard.types ?? []
    guard types.contains(Self.marker) || types.contains(.transient) else {
      print("剪贴板里已经是别的内容，保持不动。")
      return
    }
    users?.write(to: pasteboard)
  }

  // MARK: 场景

  private func run(_ scenario: Scenario) async -> Tally {
    var tally = Tally()
    for round in 0..<count {
      guard interruption == nil else { break }
      do {
        try await prepare()
        switch scenario {
        case .empty: tally.times += try await empty(round)
        case .replace: tally.times += try await replace(round)
        case .doubleReturn: tally.times += try await doubleReturn(round)
        case .fillThenReturn: tally.times += try await fillThenReturn(round)
        case .focusLost: try await focusLost(round)
        case .imageClipboard: tally.times += try await imageClipboard(round)
        case .bringIn: tally.times += try await bringIn(round)
        }
        tally.passed += 1
      } catch let error as Mismatch {
        // 切走前台会让正在跑的这一轮失败，那不算它的错。
        if interruption != nil { break }
        tally.failures.append("第 \(round + 1) 轮：\(error.text)")
        print("  ✗ \(scenario.rawValue) 第 \(round + 1) 轮：\(error.text)")
      } catch {
        // 不标记的话，没跑完会被当成“没有失败”。
        interrupt(error is Interrupted ? "测试窗口不在最前面" : "测试窗口意外退出")
        break
      }
    }
    return tally
  }

  /// 每轮开始前确认前台就是测试窗口。
  private func prepare() async throws {
    if frontPID() != target.pid { try await bringToFront(target, from: decoy) }
    guard maySend() else { throw Interrupted() }
  }

  private func empty(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: true), first = "Hello \(round) 👋"
    try await reset("")
    var times = [try await fill(first, replacingAll: false)]
    var want = first
    if round % 3 == 2 {
      // 紧接着再填一次，恢复不能互相打架。
      times.append(try await fill(" again", replacingAll: false))
      want += " again"
    }
    try await expectText(want)
    try await expectRestored(old)
    return times
  }

  private func replace(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: true), text = "Can we move it to Thursday? #\(round)\nThanks"
    try await reset("明天下午的会能不能改到周四\n第二行")
    let ms = try await fill(text, replacingAll: true)
    try await expectText(text)
    try await expectRestored(old)
    return [ms]
  }

  private func imageClipboard(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: false)
    try await reset("")
    let ms = try await fill("image \(round)", replacingAll: false)
    try await expectText("image \(round)")
    try await expectRestored(old)
    return [ms]
  }

  private func doubleReturn(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: true), text = "Double return \(round)", key: CGKeyCode = round % 2 == 0 ? 36 : 76
    try await reset("中文原文")
    var user: Task<Void, Never>?
    defer { user?.cancel() }
    // 浮条隐藏之后才开始连按：更早的回车本来就该归浮条。
    let ms = try await fill(text, replacingAll: true) {
      user = Task { while !Task.isCancelled, self.pressReturn(key) { await sleep(.random(in: 15...70)) } }
    }
    user?.cancel()
    await user?.value
    await sleep(60)
    _ = pressReturn(key)
    await sleep(100)
    _ = pressReturn(key)
    try await expectText(text)
    // 放开以后，用户自己按的回车必须能进去。
    await sleep(500)
    guard pressReturn(key) else { throw Interrupted() }
    await sleep(120)
    let state = try await target.ask(.init(name: .state))
    let leaked = state.returns - 1
    if leaked > 0 { leakedReturns += leaked }
    if leaked > 0 { throw Mismatch(text: "漏进 \(leaked) 次回车") }
    if leaked < 0 { throw Mismatch(text: "填完 0.6 秒后回车仍被拦着") }
    if state.strayUps > 0 { throw Mismatch(text: "漏进 \(state.strayUps) 次只有抬起、没有按下的回车") }
    try await expectRestored(old)
    return [ms]
  }

  /// 看过译文，填完紧接着又按一次回车要发出去：不管多快，这一下都要到，而且只能在译文之后到。
  private func fillThenReturn(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: true), text = "Send it \(round)", gap = [110, 160, 220, 300, 420][round % 5]
    try await reset("")
    var user: Task<Void, Never>?
    let ms = try await fill(text, replacingAll: false, reviewed: true) {
      user = Task { await sleep(gap); _ = self.pressReturn(36) }
    }
    await user?.value
    await sleep(250)
    let state = try await target.ask(.init(name: .state))
    guard state.returns == 1 else { throw Mismatch(text: "隔 \(gap) ms 再按回车，到了 \(state.returns) 次，应为 1 次") }
    guard state.textAtReturn == text else { throw Mismatch(text: "隔 \(gap) ms 再按回车，到的时候框里是“\(state.textAtReturn ?? "")”") }
    try await expectRestored(old)
    return [ms]
  }

  private func focusLost(_ round: Int) async throws {
    guard let decoy else { return }
    let old = putSentinel(text: true), before = "原有文字", text = "Focus lost \(round)"
    try await reset(before)
    _ = try await decoy.ask(.init(name: .reset, text: ""))
    try await flashBar()
    let filling = Task { await bridge.fill(text, into: targetInfo(), replacingAll: true, erasing: 0, sending: false, reviewed: false) }
    await sleep(.random(in: 0...220))
    try await bringToFront(decoy, from: target)
    let result = await filling.value
    if interruption != nil { throw Interrupted() }
    await sleep(150)
    let state = try await target.ask(.init(name: .state)), other = try await decoy.ask(.init(name: .state))
    guard other.text.isEmpty, other.returns == 0 else { throw Mismatch(text: "文字或回车进了旁边的窗口：\(other)") }
    switch result {
    case .filled:
      guard state.text == text else { throw Mismatch(text: "报告已填入，文字却是“\(state.text)”") }
      try await expectRestored(old)
    case .targetChanged:
      guard state.text == before else { throw Mismatch(text: "报告窗口变了，文字却成了“\(state.text)”") }
    default: throw Mismatch(text: "结果是 \(result)")
    }
  }

  private func bringIn(_ round: Int) async throws -> [Int] {
    let old = putSentinel(text: true), start: ContinuousClock.Instant
    switch round % 3 {
    case 0:
      let text = "已经打好的中文 \(round)\n第二行"
      try await reset(text)
      try await flashBar()
      start = .now
      let result = await bridge.bringIn(from: targetInfo())
      let ms = start.duration(to: .now).ms
      if interruption != nil { throw Interrupted() }
      guard result == .text(text) else { throw Mismatch(text: "带入得到 \(result)") }
      let state = try await target.ask(.init(name: .state))
      guard state.selectionLength == (text as NSString).length else { throw Mismatch(text: "带入后没有保持全选：\(state)") }
      guard ClipboardSnapshot.take(from: pasteboard) == old else { throw Mismatch(text: "带入后剪贴板没恢复") }
      let filled = try await fill("Replaced \(round)", replacingAll: true)
      try await expectText("Replaced \(round)")
      try await expectRestored(old)
      return [ms, filled]
    case 1:
      try await reset("")
      try await flashBar()
      start = .now
      let result = await bridge.bringIn(from: targetInfo())
      if interruption != nil { throw Interrupted() }
      guard result == .nothing else { throw Mismatch(text: "空框带入得到 \(result)") }
      guard ClipboardSnapshot.take(from: pasteboard) == old else { throw Mismatch(text: "空框带入动了剪贴板") }
    default:
      try await reset("看这个", withImage: true)
      try await flashBar()
      start = .now
      let result = await bridge.bringIn(from: targetInfo())
      if interruption != nil { throw Interrupted() }
      guard result == .hasAttachments("看这个") else { throw Mismatch(text: "带图片的框得到 \(result)") }
      guard ClipboardSnapshot.take(from: pasteboard) == old else { throw Mismatch(text: "带图片时剪贴板没恢复") }
      await bridge.collapseSelection(in: targetInfo())
      await sleep(100)
      let state = try await target.ask(.init(name: .state))
      guard state.selectionLength == 0, state.selectionStart == 4 else { throw Mismatch(text: "没有取消全选：\(state)") }
    }
    return [start.duration(to: .now).ms]
  }

  // MARK: 步骤

  private func flashBar() async throws {
    guard await bar.flash() else { throw Mismatch(text: "测试浮条没拿到键盘，这一轮不算数") }
  }

  private func targetInfo() -> Target {
    Target(pid: target.pid, bundleID: nil, name: "填入测试窗口", windowFrame: nil)
  }

  private func reset(_ text: String, withImage: Bool = false) async throws {
    _ = try await target.ask(.init(name: .reset, text: text, withImage: withImage))
  }

  /// 和真实使用一样：浮条先占着键盘，隐藏后立刻填。
  private func fill(_ text: String, replacingAll: Bool, reviewed: Bool = false, meanwhile: () -> Void = {}) async throws -> Int {
    try await flashBar()
    guard maySend() else { throw Interrupted() }
    meanwhile()
    let start = ContinuousClock.now
    let result = await bridge.fill(text, into: targetInfo(), replacingAll: replacingAll, erasing: 0, sending: false, reviewed: reviewed)
    let ms = start.duration(to: .now).ms
    if interruption != nil { throw Interrupted() }
    guard result == .filled else { throw Mismatch(text: "填入结果是 \(result)，用了 \(ms) ms") }
    return ms
  }

  private func expectText(_ want: String) async throws {
    var got = ""
    for _ in 0..<30 {
      got = try await target.ask(.init(name: .state)).text
      if got == want { return }
      await sleep(20)
    }
    throw Mismatch(text: "文字是“\(got)”，应为“\(want)”")
  }

  /// 只看类型等恢复：直接读内容会触发延迟提供，还可能引出系统询问。
  private func expectRestored(_ want: ClipboardSnapshot) async throws {
    for _ in 0..<130 {
      if interruption != nil { throw Interrupted() }
      if pasteboard.types?.contains(Self.marker) == true {
        guard ClipboardSnapshot.take(from: pasteboard) == want else { throw Mismatch(text: "剪贴板恢复得不完整") }
        return
      }
      await sleep(20)
    }
    throw Mismatch(text: "剪贴板没恢复，现在的类型：\((pasteboard.types ?? []).map(\.rawValue))")
  }

  private func putSentinel(text: Bool) -> ClipboardSnapshot {
    let id = Data(UUID().uuidString.utf8)
    let items: [[ClipboardSnapshot.Entry]] = text
      ? [[.init(type: .string, data: Data("测试前的剪贴板".utf8)), .init(type: Self.marker, data: id)]]
      : [[.init(type: .png, data: samplePNG()), .init(type: Self.marker, data: id)],
         [.init(type: .html, data: Data("<b>第二个条目</b>".utf8)), .init(type: .string, data: Data("第二个条目".utf8))]]
    let snapshot = ClipboardSnapshot(items: items)
    snapshot.write(to: pasteboard)
    return snapshot
  }

  /// 这一下要像真键盘那样发到全局，才能检验拦截。发之前必须确认前台是测试窗口。
  private func pressReturn(_ key: CGKeyCode) -> Bool {
    guard maySend(), let source = CGEventSource(stateID: .hidSystemState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
    source.localEventsSuppressionInterval = 0
    down.flags = []
    up.flags = []
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    return true
  }

  private func bringToFront(_ window: Helper, from current: Helper?) async throws {
    if interruption != nil { throw Interrupted() }
    if let current { _ = try await current.ask(.init(name: .yield, pid: window.pid)) }
    _ = try await window.ask(.init(name: .activate))
    for round in 0..<100 {
      if frontPID() == window.pid { return }
      if isUnattended, round == 20 { makeFrontmost(window.pid) }
      if interruption != nil { throw Interrupted() }
      await sleep(10)
    }
    throw Mismatch(text: "1 秒内没能把测试窗口切到最前面")
  }

  // MARK: 报告

  private func report(_ results: [(Scenario, Tally)], _ locating: [String]) -> Int32 {
    print("\n场景              通过  失败  填入耗时（毫秒）")
    for (scenario, tally) in results {
      let times = tally.times.sorted()
      func at(_ p: Double) -> Int { times[min(times.count - 1, Int(Double(times.count) * p))] }
      let spread = times.isEmpty ? "—" : "最短 \(times[0])  中位 \(at(0.5))  95% \(at(0.95))  最长 \(times[times.count - 1])"
      print(scenario.rawValue.padding(toLength: 18, withPad: " ", startingAt: 0)
        + "\(tally.passed)".padding(toLength: 6, withPad: " ", startingAt: 0)
        + "\(tally.failures.count)".padding(toLength: 6, withPad: " ", startingAt: 0) + spread)
    }
    print("漏进来的回车：\(leakedReturns)")
    let failures = locating + results.flatMap { scenario, tally in tally.failures.map { "\(scenario.rawValue) \($0)" } }
    if !failures.isEmpty { print("\n失败明细：\n" + failures.joined(separator: "\n")) }
    if let interruption { print("没有跑完，被打断：\(interruption)"); return 3 }
    let stolen = watch.stop()
    if let stolen { print(stolen) }
    return failures.isEmpty ? 0 : stolen == nil ? 1 : 4
  }
}

/// 假浮条：和真的一样，不激活本程序，但会拿走键盘。
private final class MiniBar {
  private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
  private let panel = Panel(contentRect: NSRect(x: 300, y: 320, width: 320, height: 60),
                            styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
  init() {
    panel.level = .floating
    panel.title = "测试浮条"
    // 本程序从不激活，面板默认会因此不显示。
    panel.hidesOnDeactivate = false
  }

  /// 出现、拿到键盘、立刻隐藏。返回是否真的拿到过键盘。
  func flash() async -> Bool {
    panel.makeKeyAndOrderFront(nil)
    for _ in 0..<50 where !panel.isKeyWindow { await sleep(10) }
    await sleep(60)
    let wasKey = panel.isKeyWindow
    panel.orderOut(nil)
    return wasKey
  }
}

/// 子进程里的一个测试窗口。
final class Helper {
  struct Gone: Error {}
  private let process = Process()
  private let input = Pipe(), output = Pipe()
  private var waiting: [CheckedContinuation<WindowState, Error>] = []
  private var buffer = Data()
  var pid: pid_t { process.processIdentifier }

  init(title: String) throws {
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--target-window", title]
    process.standardInput = input
    process.standardOutput = output
    // 窗口意外退出时，写管道会触发 SIGPIPE 直接杀掉本程序，剪贴板就来不及还原。
    signal(SIGPIPE, SIG_IGN)
    output.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      DispatchQueue.main.async { self?.receive(data) }
    }
    try process.run()
  }

  func ask(_ command: Command) async throws -> WindowState {
    guard process.isRunning else { throw Gone() }
    let line = try JSONEncoder().encode(command) + Data("\n".utf8)
    return try await withCheckedThrowingContinuation {
      waiting.append($0)
      try? input.fileHandleForWriting.write(contentsOf: line)
    }
  }

  func stop() {
    output.fileHandleForReading.readabilityHandler = nil
    if process.isRunning { process.terminate() }
  }

  private func receive(_ data: Data) {
    if data.isEmpty {
      output.fileHandleForReading.readabilityHandler = nil
      waiting.forEach { $0.resume(throwing: Gone()) }
      waiting = []
      return
    }
    buffer += data
    while let end = buffer.firstIndex(of: 10) {
      let line = buffer[buffer.startIndex..<end]
      buffer = Data(buffer[(end + 1)...])
      guard !waiting.isEmpty, let state = try? JSONDecoder().decode(WindowState.self, from: line) else { continue }
      waiting.removeFirst().resume(returning: state)
    }
  }
}
