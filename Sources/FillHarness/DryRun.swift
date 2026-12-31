import AppKit
import YiTiaoCore
import YiTiaoPlatform

/// 用假的目标软件和临时命名剪贴板跑完整流程。不发按键、不抢焦点、不碰通用剪贴板。
final class DryRun {
  private var passed = 0
  private var failed = 0

  func run(part: [Int]) async -> Int32 {
    let groups: [(String, () async -> Void)] = [
      ("窗口坐标", windowFrames), ("回车拦截的判断", returnFilter), ("按键事件的内容", strokes), ("看过译文再按回车", queuedReturn),
      ("跨进程延迟取译文", crossProcess),
      ("填入", fills), ("直接发送", sends), ("终端里核对", terminalChecks), ("终端里发送", terminalSends), ("没人动过的框", untouched), ("自动打开的判断", autoOpening), ("存下打的字", typingHold), ("恢复剪贴板", restores), ("填入失败的各种情况", fillFailures), ("等待焦点和修饰键", readiness),
      ("剪贴板读取被拒", denied), ("带入", bringIns), ("取消全选", collapse),
    ]
    // 每个用例都用自己的剪贴板，分几份同时跑也不会互相影响。
    for (index, (name, body)) in groups.enumerated() where part.isEmpty || index % part[1] == part[0] - 1 {
      let before = failed, start = ContinuousClock.now
      await body()
      print("\(failed == before ? "通过" : "失败")  \(name)  \(start.duration(to: .now).ms) ms")
    }
    print("合计：通过 \(passed) 项，失败 \(failed) 项")
    return failed == 0 ? 0 : 1
  }

  private func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
    if ok { passed += 1; return }
    failed += 1
    print("  ✗ \(what)  \(detail())")
  }
  private func equal<T: Equatable>(_ got: T, _ want: T, _ what: String) { expect(got == want, what, "得到 \(got)，应为 \(want)") }

  // MARK: 纯逻辑

  private func windowFrames() async {
    func window(_ pid: Int, _ layer: Int, _ r: CGRect, alpha: Double = 1) -> [String: Any] {
      [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
       kCGWindowBounds as String: r.dictionaryRepresentation]
    }
    let list = [
      window(9, 0, CGRect(x: 0, y: 0, width: 800, height: 600)),
      window(7, 25, CGRect(x: 0, y: 0, width: 800, height: 600)),
      window(7, 0, CGRect(x: 0, y: 0, width: 800, height: 600), alpha: 0),
      window(7, 0, CGRect(x: 50, y: 50, width: 90, height: 24)),
      window(7, 0, CGRect(x: 100, y: 200, width: 900, height: 700)),
      window(7, 0, CGRect(x: 0, y: 0, width: 1000, height: 800)),
    ]
    let main = WindowLocator.frontWindowFrame(of: 7, in: list, mainDisplayHeight: 1117)
    equal(main, CGRect(x: 100, y: 217, width: 900, height: 700), "主屏窗口，跳过别的程序、浮层、透明和小窗口")
    // 副屏在主屏上方：CG 的 y 为负，AppKit 的 y 大于主屏高度。
    let above = [window(7, 0, CGRect(x: -300, y: -1000, width: 600, height: 400))]
    equal(WindowLocator.frontWindowFrame(of: 7, in: above, mainDisplayHeight: 1117), CGRect(x: -300, y: 1717, width: 600, height: 400), "副屏在上方")
    let below = [window(7, 0, CGRect(x: 0, y: 1200, width: 600, height: 400))]
    equal(WindowLocator.frontWindowFrame(of: 7, in: below, mainDisplayHeight: 1117), CGRect(x: 0, y: -483, width: 600, height: 400), "副屏在下方")
    equal(WindowLocator.frontWindowFrame(of: 1, in: list, mainDisplayHeight: 1117), nil, "没有窗口")
  }

  private func returnFilter() async {
    let t = ContinuousClock.now, end = t + .seconds(1), before = t, after = end + .milliseconds(1)
    var f = ReturnKeyFilter(releaseAt: end)
    equal(f.swallows(key: 0, isDown: true, isRepeat: false, at: before), false, "别的键放行")
    equal(f.swallows(key: 36, isDown: true, isRepeat: false, at: before), true, "吃掉回车按下")
    equal(f.swallows(key: 36, isDown: false, isRepeat: false, at: before), true, "吃掉回车抬起")
    equal(f.swallows(key: 76, isDown: true, isRepeat: false, at: before), true, "吃掉小键盘回车按下")
    equal(f.swallows(key: 76, isDown: true, isRepeat: true, at: after), true, "按住不放：放开后的连发也吃掉")
    equal(f.swallows(key: 76, isDown: false, isRepeat: false, at: after), true, "按住不放：放开后的抬起也吃掉")
    equal(f.held, [], "没有残留")
    equal(f.swallows(key: 76, isDown: true, isRepeat: false, at: after), false, "放开后新按的回车放行")
    equal(f.swallows(key: 76, isDown: false, isRepeat: false, at: after), false, "对应的抬起也放行")
    var g = ReturnKeyFilter(releaseAt: end, held: [36])
    equal(g.swallows(key: 36, isDown: true, isRepeat: true, at: after), true, "开始前就按着的键，连发吃掉")
    equal(g.swallows(key: 36, isDown: true, isRepeat: false, at: after), false, "抬起事件丢了，新的一次按下仍放行")
    equal(g.held, [], "放行后不再算按着")
  }

  /// 只构造事件，不发送。
  private func strokes() async {
    let wants: [(Stroke, String, NSEvent.ModifierFlags)] = [
      (.selectAll, "a", .command), (.copy, "c", .command), (.paste, "v", .command), (.moveRight, "\u{F703}", [])]
    for (stroke, characters, modifiers) in wants {
      guard let events = stroke.events(), events.count == 2 else { expect(false, "\(stroke) 造不出事件"); continue }
      equal(events.map(\.type), [.keyDown, .keyUp], "\(stroke) 有按下也有抬起")
      for event in events {
        let seen = NSEvent(cgEvent: event)
        equal(seen?.charactersIgnoringModifiers, characters, "\(stroke) 的字符")
        equal(seen?.modifierFlags.intersection([.command, .shift, .control, .option]), modifiers, "\(stroke) 的修饰键")
        equal(event.getIntegerValueField(.eventSourceUserData), Stroke.mark, "\(stroke) 带着自己的记号")
      }
    }
  }

  // MARK: 剪贴板

  /// 真正隔着进程取一次，验证延迟提供和标记。
  private func crossProcess() async {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let clipboard = Clipboard(pasteboard) { .alwaysAllow }
    let text = "第一行 👋\nline 2"
    let offer = clipboard.offer(text)
    let count = pasteboard.changeCount
    await sleep(100)
    equal(offer.isTaken, false, "没人来取时不算取走")
    let output = await Self.readInChild(pasteboard.name.rawValue)
    let lines = output.split(separator: "\n", maxSplits: 1).map(String.init)
    equal(offer.isTaken, true, "子进程取走后能知道")
    equal(lines.last, text, "子进程读到译文")
    for marker in [NSPasteboard.PasteboardType.transient, .concealed, .autoGenerated] {
      expect(lines.first?.contains(marker.rawValue) == true, "子进程看得到标记 \(marker.rawValue)", output)
    }
    equal(pasteboard.changeCount, count, "取走不改变 changeCount")
  }

  static func printPasteboard(named name: String) {
    let pasteboard = NSPasteboard(name: .init(name))
    print((pasteboard.types ?? []).map(\.rawValue).joined(separator: " "))
    print(pasteboard.string(forType: .string) ?? "", terminator: "")
  }

  private static func readInChild(_ name: String) async -> String {
    await withCheckedContinuation { done in
      let process = Process(), pipe = Pipe()
      process.executableURL = Bundle.main.executableURL
      process.arguments = ["--read-pasteboard", name]
      process.standardOutput = pipe
      process.terminationHandler = { _ in
        done.resume(returning: String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
      }
      do { try process.run() } catch { process.terminationHandler = nil; done.resume(returning: "启动失败：\(error)") }
    }
  }

  // MARK: 填入

  private func fills() async {
    let rig = Rig()
    let result = await rig.fill("Hello")
    equal(result.0, .filled, "空框填入")
    equal(rig.text, "Hello", "空框填入的文字")
    equal(rig.strokes, [.paste], "空框只按 ⌘V")
    expect(result.1 < 500, "空框填入不让人等", "\(result.1) ms")
    equal(rig.returns.map(\.released), [.milliseconds(300)], "填完再拦 0.3 秒")

    let all = Rig(text: "中文原文")
    equal(await all.fill("English", replacingAll: true).0, .filled, "整段替换")
    equal(all.text, "English", "整段替换的文字")
    equal(all.strokes, [.selectAll, .paste], "先全选再粘贴")

    let digits = Rig(text: "3")
    equal(await digits.fill("At 3 o'clock", erasing: 1).0, .filled, "前面打了数字")
    equal(digits.text, "At 3 o'clock", "先删掉框里的数字，不重复")

    let append = Rig(text: "已有 ")
    equal(await append.fill("more").0, .filled, "追加")
    equal(append.text, "已有 more", "追加不动原有文字")

    let slow = Rig()
    slow.latency = .milliseconds(1500)
    equal(await slow.fill("slow").0, .filled, "目标软件慢 1.5 秒")
    await slow.idle()
    equal(slow.text, "slow", "慢的软件也贴进译文")
    await sleep(500)
    expect(slow.clipboard != slow.original, "刚被取走时不急着恢复，免得再读一遍读到旧内容")
    await slow.untilRestored()
    equal(slow.clipboard, slow.original, "慢的软件之后也恢复剪贴板")
  }

  private func terminalChecks() async {
    func holds(_ text: String, _ before: String, _ after: String = "\n────") -> Bool { TerminalInput.check(text, .init(before: before, after: after)) == .onlyThis }
    equal(holds("Hello there", "旧内容\n❯\u{A0}Hello there"), true, "提示符后面正好是这句")
    equal(holds("Hello there my friend", "❯ Hello there\n  my friend"), true, "折成两行")
    equal(holds("a\nb", "› a\n  b"), true, "本来就有换行")
    equal(holds("Hello", "│ > Hello", "      │\n╰──╯"), true, "带边框的输入框")
    equal(holds(" Hello", "❯ Hello"), true, "前面补的空格不算")
    equal(holds("Hello", "❯ 草稿 Hello"), false, "前面有草稿")
    equal(holds("Hello", "❯ Hello", " 后面的草稿\n──"), false, "光标后面还有草稿")
    equal(holds("Hello", "❯ 第一行草稿\n  Hello"), false, "上一行有草稿")
    equal(holds("Hello", "❯ Hell"), false, "还没画完")
    equal(holds("Hello", "❯ "), false, "还没画出来")
    equal(holds("Hello", "me@mac ~ % Hello"), false, "命令行不发，免得当命令执行")
    equal(holds("Hello", "[Pasted text #1 +3 lines]"), false, "长文被折叠成一个标记")
    equal(holds("Hello", ""), false, "什么都读不到")
    equal(holds("", "❯ "), false, "没有字")

    // 用户自己先放进框里的东西，跟这句一起发。
    equal(holds("Hello there", "❯\u{A0}/review Hello there"), true, "前面是 /命令")
    equal(holds("Hello there", "❯\u{A0}/plugin:do-it\n  Hello there"), true, "命令后面折了行")
    equal(holds("Hello", "❯\u{A0}[Image #1] Hello"), true, "前面有图片")
    equal(holds("Hello", "❯\u{A0}/fix [Image #1] [Image #12] @src/a-b.swift Hello"), true, "命令、图片、文件都有")
    equal(holds("Hello", "❯\u{A0}/review 草稿 Hello"), false, "命令后面还有草稿")
    equal(holds("Hello", "❯\u{A0}/usr/bin/rm Hello"), false, "路径不是命令")
    equal(holds("Hello", "❯\u{A0}[Pasted text #1 +9 lines] Hello"), false, "用户之前贴的长文算草稿")
    equal(holds("Hello", "❯\u{A0}第一行\n  > /x Hello"), false, "草稿里的引用符号不是提示符")

    // 命令行的提示符也常是 ❯。
    func check(_ before: String, _ after: String) -> TerminalInput.Check { TerminalInput.check("Hello", .init(before: before, after: after)) }
    equal(check("~/code\n❯ Hello", ""), .notDialog, "命令行的 ❯ 不发")
    equal(check("~/code\n❯ Hello", "\n\n"), .notDialog, "命令行下面是空的也不发")
    equal(check("────────\n❯ Hello", "\n"), .onlyThis, "上面有边框就是对话框")
    equal(check("❯ Hello", "\n────────\n 状态"), .onlyThis, "下面有边框也是")
    equal(check("❯\u{A0}Hello", "\n"), .onlyThis, "后面跟不换行空格的是 Claude Code")
    equal(check("❯\u{A0}Hello", "\n  第二行草稿\n────"), .otherText, "光标下面一行还有草稿")
    equal(check("› Hello", "\n\n  状态"), .onlyThis, "Codex 没有边框")
    equal(check("──────── 译条 ──\n❯ Hello", "\n"), .onlyThis, "边框上写着会话名也认得")
    equal(check("❯\u{A0}Hello", "\n──────── 译条 ──\n 状态\n────────"), .onlyThis, "下边框写着字，下面的状态栏不算草稿")
    equal(TerminalInput.check("Hello", nil), .unreadable, "读不到")

    // Claude 提问时“自己写答案”的那一行。版式取自 Claude Code 2.1.354。
    let options = "❯\u{A0}问我\n────────\n  Ask · 方案\n\n  用哪个？\n    1. 甲\n       第一个\n    2. 乙\n       第二个\n", hints = "\n\n  ↑/↓ to navigate · enter to submit"
    equal(check(options + "  ❯ 3. Hello", hints), .onlyThis, "提问里自己写的答案")
    equal(check(options + "\0\0❯\03.\0Hello", "\0\0\0" + hints), .onlyThis, "没写过的格子读出来是空字符")
    equal(TerminalInput.check("Hello there my friend", .init(before: options + "  ❯ 3. Hello there\n       my friend", after: hints)), .onlyThis, "答案折成两行")
    equal(check(options + "  ❯ 3. 先写了 Hello", hints), .otherText, "答案里还有别的字")
    equal(check(options + "  ❯ 3. Hello", " 后面还有" + hints), .otherText, "答案后面还有字")
    equal(check(options + "  ❯ 3. [✔] Hello", "\n       Submit" + hints), .multipleChoice, "多选题的回车不是提交")
    equal(check("❯\u{A0}引用：\n  ❯ 3. Hello", "\n────"), .otherText, "草稿里抄来的选项不算")
    equal(check("~\n  ❯ 3. Hello", "\n"), .notDialog, "上面没有别的选项，不是提问")
    let shape = TerminalInput.shape(.init(before: "密码 abc123\n  ❯ 3. Hello", after: "\n────────"))
    equal(shape, "汉汉_aaa99(9) / __❯_9._a(12) ▏(0) / ────────(边框)", "日志里只有字符的种类")

    // 折叠起来的长文。
    func folded(_ before: String, _ collapses: Bool = true) -> TerminalInput.Check { TerminalInput.check("Hello", .init(before: before, after: "\n────"), collapses: collapses) }
    equal(folded("❯\u{A0}[Pasted text #1 +3 lines]"), .onlyThis, "Claude Code 的折叠标记")
    equal(folded("› [Pasted Content 1234 chars]"), .onlyThis, "Codex 的折叠标记")
    equal(folded("❯\u{A0}/review [Pasted text #2]"), .onlyThis, "命令加折叠标记")
    equal(folded("❯\u{A0}[Pasted text #1] [Pasted text #2]"), .otherText, "前面还有一段用户贴的")
    equal(folded("❯\u{A0}[Pasted text #1]", false), .notSeen, "贴之前就有标记，分不清是谁的")
    equal(TerminalInput.endsCollapsed(.init(before: "❯\u{A0}[Pasted text #1 +3 lines] ", after: "")), true, "认得出框里已有标记")
    equal(TerminalInput.endsCollapsed(.init(before: "❯\u{A0}见 [1]", after: "")), false, "普通方括号不是")

    // 带入。汉字占两格，第二格读出来是空字符。
    func draft(_ before: String, _ after: String = "\n────") -> TerminalInput.Draft { TerminalInput.draft(in: .init(before: before, after: after)) }
    let line = String(repeating: "─", count: 30)
    equal(draft("❯\u{A0}你\0好\0吗\0"), .text("你好吗"), "汉字后面的空字符去掉")
    equal(draft("❯\u{A0}看\0 PRD\0ok"), .text("看 PRD ok"), "没写过的格子是空格")
    equal(draft("\(line)\n❯\u{A0}一\0二\0三\0四\0五\0六\0七\0八\0九\0十\0一\0二\0\n  接\0着\0"), .text("一二三四五六七八九十一二接着"), "折的行接回去")
    equal(draft("\(line)\n❯\u{A0}短\0\n  另\0一\0行\0"), .text("短\n另一行"), "自己换的行留着")
    equal(draft("\(line)\n❯\u{A0}please look at this long\n  sentence"), .text("please look at this long sentence"), "英文折行补空格")
    equal(draft("❯\u{A0}", "试试问点什么\n────"), .empty, "灰色提示不算字")
    equal(draft("❯\u{A0}你好", "后面\n────"), .unknown, "光标不在最后")
    equal(draft("❯\u{A0}第一行\n  "), .text("第一行"), "光标在新的空行上")
    equal(draft("❯\u{A0}看这个 [Image #1]"), .hasAttachments, "有图片就不替换")
    equal(draft("me@mac ~ % ls"), .unknown, "命令行不碰")
    equal(draft("~\n❯ ls", "\n"), .unknown, "命令行的 ❯ 也不碰")

    // 问光标在哪：答得上就用，答不上不干等。
    let quick = await CaretLocator.look(in: 1, within: .milliseconds(200)) { _ in .init(role: "AXTextArea", caret: CGRect(x: 1, y: 2, width: 0, height: 16)) }
    equal(quick?.caret, CGRect(x: 1, y: 2, width: 0, height: 16), "答得上")
    let asked = ContinuousClock.now
    let slow = await CaretLocator.look(in: 1, within: .milliseconds(60)) { _ in Thread.sleep(forTimeInterval: 0.6); return .init(role: "AXTextArea") }
    equal(slow == nil, true, "太慢就当没答上"); equal(asked.duration(to: .now) < .milliseconds(300), true, "不干等")

    let caret = CGRect(x: 300, y: 200, width: 0, height: 18), window = CGRect(x: 100, y: 100, width: 800, height: 600)
    let last = LastCaret(pid: 7, window: window, caret: caret)
    equal(last.caret(pid: 7, window: window.offsetBy(dx: 10, dy: -20)), caret.offsetBy(dx: 10, dy: -20), "终端答不上时用上次的光标位置，跟着窗口走")
    equal(last.caret(pid: 7, window: window.insetBy(dx: 10, dy: 0)), nil, "窗口大小变了就不用")
    equal(last.caret(pid: 8, window: window), nil, "换了程序不用")
  }

  private func terminalSends() async {
    let rig = Rig(app: "com.googlecode.iterm2")
    rig.placeholder = "试试问点什么"
    var watched = 0
    rig.bridge.onSend = { watched += 1 }
    equal(rig.bridge.checksBySelecting(in: rig.target, replacingAll: false, erasing: 0), false, "终端里不用盖住输入框")
    let first = await rig.fill("Hello from the terminal, this one is long enough to wrap", sending: true)
    equal(first.0, .sent, "终端里直接发送")
    equal(rig.strokes, [.paste, .send], "只贴、只按回车，不全选")
    equal(rig.sent, ["Hello from the terminal, this one is long enough to wrap"], "发出去的内容")
    equal(watched, 1, "按下发送时说一声")
    print("  终端里发一句用了 \(first.1) ms")
    await rig.untilRestored()
    equal(rig.clipboard, rig.original, "发送后剪贴板也恢复")

    let draft = Rig(text: "草稿 ", app: "com.googlecode.iterm2")
    equal(await draft.fill("Hello", sending: true).0, .filledNotSent(.otherText), "终端里有草稿就不发")
    equal(draft.strokes, [.paste], "没发成也不全选")
    let shell = Rig(app: "com.googlecode.iterm2")
    shell.prompt = "me@mac ~ % "
    equal(await shell.fill("rm it", sending: true).0, .filledNotSent(.notDialog), "命令行里不发")
    equal(shell.sent, [], "没有当命令执行")
    let newline = Rig(app: "com.googlecode.iterm2")
    newline.returnIsNewline = true
    equal(await newline.fill("Hello", sending: true).0, .filledNotSent(.notAccepted), "回车只换行时如实说没发")
    equal(newline.sent, [], "没有发出去")

    let command = Rig(text: "/review ", app: "com.googlecode.iterm2")
    equal(await command.fill("Hello", sending: true).0, .sent, "先打了 /命令，跟这句一起发")
    equal(command.sent, ["/review Hello"], "命令和译文都在")

    let quickShell = Rig(app: "com.googlecode.iterm2")
    quickShell.prompt = "~/code\n❯ "; quickShell.below = ""
    let refused = await quickShell.fill("rm it", sending: true)
    equal(refused.0, .filledNotSent(.notDialog), "命令行的提示符是 ❯ 也不发")
    equal(quickShell.sent, [], "没有当命令执行")
    expect(refused.1 < 600, "看清楚了就马上说，不白等", "\(refused.1) ms")

    let busy = Rig(app: "com.googlecode.iterm2")
    busy.blindLooks = 40
    equal(await busy.fill("Hello", sending: true).0, .sent, "终端忙、一时答不上来，等它")
    let blind = Rig(app: "com.googlecode.iterm2")
    blind.blindLooks = .max
    equal(await blind.fill("Hello", sending: true).0, .filledNotSent(.cannotCheck), "一直读不到就不发")

    let long = String(repeating: "This is a long paragraph. ", count: 30)
    let folded = Rig(app: "com.googlecode.iterm2")
    folded.draws = { $0.count > 400 ? "[Pasted text #1 +3 lines]" : $0 }
    equal(await folded.fill(long, sending: true).0, .sent, "长文折叠成标记也发")
    equal(folded.sent, [long], "发的是全文")
    let theirs = Rig(text: "用户贴的", app: "com.googlecode.iterm2")
    theirs.draws = { _ in "[Pasted text #1 +3 lines]" }
    equal(await theirs.fill(long, sending: true).0, .filledNotSent(.cannotCheck), "框里原来就有标记，不发")

    let secret = "A private sentence"
    let noted = Rig(text: "草稿", app: "com.googlecode.iterm2")
    _ = await noted.fill(secret, sending: true)
    _ = await noted.fill(secret)
    equal(noted.notes.count, 1, "没发送时记一笔，正常填入不记")
    expect(noted.notes.allSatisfy { $0.contains("otherText") && !$0.contains("private") && !$0.contains("草稿") }, "日志里有原因、没有内容", noted.notes.joined())

    // 带入已经打好的字，再整段换成译文。
    let typed = Rig(text: "明天下午的会\n改到周四", app: "com.googlecode.iterm2")
    equal(await typed.bridge.bringIn(from: typed.target), .text("明天下午的会改到周四"), "终端里带入已打好的字")
    equal(typed.strokes, [], "带入时不碰框里的字")
    equal(typed.clipboard, typed.original, "也不碰剪贴板")
    await typed.bridge.collapseSelection(in: typed.target)
    equal(typed.strokes, [], "取消时也不用做什么")
    equal(await typed.fill("Move it to Thursday", replacingAll: true, sending: true).0, .sent, "换成译文并发送")
    equal(typed.sent, ["Move it to Thursday"], "原来的字清干净了")
    equal(typed.strokes, [.clearLine, .clearLine, .clearLine, .paste, .send], "一行一行删，删干净就停")
    let stuck = Rig(text: "明天", app: "com.googlecode.iterm2")
    stuck.ignoresClear = true
    _ = await stuck.bridge.bringIn(from: stuck.target)
    equal(await stuck.fill("Tomorrow", replacingAll: true, sending: true).0, .notConsumed, "删不掉就不贴")
    equal(stuck.text, "明天", "原来的字还在")
    let swapped = Rig(text: "明天", app: "com.googlecode.iterm2")
    _ = await swapped.bridge.bringIn(from: swapped.target)
    swapped.text = "另一段草稿"
    equal(await swapped.fill("Tomorrow", replacingAll: true).0, .notConsumed, "框里换成了别的字就不删")
    equal(swapped.text, "另一段草稿", "别的草稿还在")
    let inShell = Rig(text: "ls", app: "com.googlecode.iterm2")
    inShell.prompt = "~\n❯ "; inShell.below = ""
    equal(await inShell.bridge.bringIn(from: inShell.target), .unrecognized, "命令行里的字不带入")
    equal(await inShell.fill("list", replacingAll: true).0, .notConsumed, "也不去删它")
    equal(inShell.text, "ls", "命令行里的字还在")
    let blank = Rig(app: "com.googlecode.iterm2")
    blank.placeholder = "试试问点什么"
    equal(await blank.bridge.bringIn(from: blank.target), .empty, "空框如实说是空的")
  }

  /// 刚发送过、之后没人碰过的框是空的，不用再核对。只要有一点拿不准，就回到全选核对。
  private func untouched() async {
    func known(_ rig: Rig, all: Bool = false, erasing: Int = 0) -> Bool { !rig.bridge.checksBySelecting(in: rig.target, replacingAll: all, erasing: erasing) }
    let rig = Rig()
    rig.bridge.watchField(true)
    equal(known(rig), false, "头一次总要核对")
    _ = await rig.fill("One", sending: true)
    equal(known(rig), true, "刚发过就知道是空的")
    equal(known(rig, all: true), false, "要整段替换说明框里有字")
    equal(known(rig, erasing: 2), false, "先打了数字说明框里有字")
    let count = rig.strokes.count
    let second = await rig.fill("Two", sending: true)
    equal(second.0, .sent, "连着发第二句")
    equal(Array(rig.strokes[count...]), [.paste, .send], "第二句不再全选")
    equal(rig.sent, ["One", "Two"], "内容都对")
    print("  不用核对时发一句用了 \(second.1) ms")

    rig.bridge.fieldTouched()
    equal(known(rig), false, "有人动过就重新核对")
    rig.text = "用户打的 "
    equal(await rig.fill("Three", sending: true).0, .filledNotSent(.otherText), "动过之后框里有草稿，不发")
    equal(known(rig), false, "没发成，框里还有字")
    rig.text = ""
    _ = await rig.fill("Four", sending: true)
    equal(known(rig), true, "又发成了")
    _ = await rig.fill("Five")
    equal(known(rig), false, "只填入没发送，框里有字")
    rig.text = ""
    _ = await rig.fill("Six", sending: true)
    rig.bridge.watchField(false)
    rig.bridge.watchField(true)
    equal(known(rig), false, "中间没人盯着，就不能再信")

    let during = Rig()
    during.bridge.watchField(true)
    _ = await during.fill("One", sending: true)
    during.onStroke = { [unowned during] in if $0 == .paste { during.bridge.fieldTouched() } }
    let from = during.strokes.count
    equal(await during.fill("Two", sending: true).0, .sent, "填的过程中有人点了鼠标，核对过照样发")
    expect(during.strokes[from...].contains(.selectAll), "这次改为全选核对")

    let alone = Rig()
    _ = await alone.fill("One", sending: true)
    equal(known(alone), false, "没人盯着时每次都核对")
  }

  private func sends() async {
    let rig = Rig()
    var result = await rig.fill("Hello", sending: true)
    equal(result.0, .sent, "空框直接发送")
    equal(rig.sent, ["Hello"], "发出去的内容")
    expect(result.1 < 1200, "第一次发送不让人久等", "\(result.1) ms")
    equal(rig.returns.last?.mode, .holdTyping, "发送期间存着打的字")
    await sleep(120)
    equal(rig.returns.last?.replays, 1, "发完把存着的字补打出来")
    equal(rig.returns.last?.calls, [], "补打之前一直存着")
    result = await rig.fill("Again", sending: true)
    equal(rig.sent, ["Hello", "Again"], "连着发第二句")
    expect(result.1 < 600, "之后每次发送更快", "\(result.1) ms")
    print("  连着发的第二句用了 \(result.1) ms")
    await rig.untilRestored()
    equal(rig.clipboard, rig.original, "发送后剪贴板也恢复")

    let draft = Rig(text: "还没写完的草稿 ")
    equal(await draft.fill("Hello", sending: true).0, .filledNotSent(.otherText), "框里有草稿就不发")
    equal(draft.sent, [], "草稿没有被发出去")
    equal(draft.text, "还没写完的草稿 Hello", "草稿和译文都在")
    equal(draft.selected, false, "核对后取消全选")
    equal(draft.returns.last?.released, .milliseconds(300), "没发成也多拦一会儿回车，不让草稿被连按发出去")

    let whole = Rig(text: "中文")
    equal(await whole.fill("English", replacingAll: true, sending: true).0, .sent, "带入的整段替换后发送")
    equal(whole.sent, ["English"], "只发译文")

    let altered = Rig()
    altered.alters = { $0.uppercased() }
    equal(await altered.fill("Hello", sending: true).0, .filledNotSent(.cannotCheck), "软件改动了文字就不发")
    equal(altered.sent, [], "改动过的没有发出去")

    let lines = Rig()
    lines.alters = { $0.replacingOccurrences(of: "\n", with: "\r\n") }
    equal(await lines.fill("a\nb", sending: true).0, .sent, "只是换行写法不同，照常发送")

    let newline = Rig()
    newline.returnIsNewline = true
    equal(await newline.fill("Hello", sending: true).0, .filledNotSent(.notAccepted), "回车只换行时如实说没发")

    let away = Rig()
    away.onStroke = { [unowned away] in if $0 == .copy { away.front = 1 } }
    equal(await away.fill("Hello", sending: true).0, .filledNotSent(.leftApp), "核对时切走了就不发")
    equal(away.sent, [], "切走后没有发送")

    let denied = Rig()
    denied.behavior = .alwaysDeny
    equal(await denied.fill("Hello", sending: true).0, .filledNotSent(.cannotCheck), "读不了剪贴板就没法核对，不发")

    let plain = Rig()
    _ = await plain.fill("Hello")
    equal(plain.returns.last?.mode, .swallow, "只填入时不碰其他按键")
  }

  private func autoOpening() async {
    func plain(_ s: String) -> Unicode.Scalar? { s.unicodeScalars.first }
    func down(_ f: inout TypingFilter, _ key: Int64, _ c: String, _ flags: CGEventFlags = []) -> TypingFilter.Verdict {
      f.verdict(key: key, character: plain(c), flags: flags, isDown: true, isRepeat: false)
    }
    var f = TypingFilter()
    equal(down(&f, 45, "n"), .pass, "没开时打字照常放行")
    f = TypingFilter()
    f.isArmed = true
    equal(down(&f, 123, "\u{F702}"), .pass, "方向键不会叫出浮条")
    equal(down(&f, 49, " "), .pass, "空格不会叫出浮条")
    equal(down(&f, 0, "a", .maskCommand), .pass, "⌘A 放行")
    equal(down(&f, 3, "f", .maskCommand), .search, "⌘F 是要搜索")
    equal(down(&f, 20, "3"), .pass, "数字直接进输入框，和输入法一样")
    equal(down(&f, 18, "1"), .pass, "数字接着进")
    equal(down(&f, 45, "N", .maskShift), .pass, "大写字母不是在打拼音")
    equal(f.digits, "", "中间隔了别的字，之前的数字不算")
    equal(down(&f, 18, "1"), .pass, "数字选词")
    equal(f.digits, "", "选词的数字没进输入框，不能算")
    equal(down(&f, 20, "3"), .pass, "又打一个数字")
    equal(down(&f, 45, "n"), .start, "第一个小写字母叫出浮条")
    equal(f.digits, "3", "带上紧挨着的数字")
    equal(down(&f, 34, "i"), .hold, "接着打的也存下")
    equal(f.verdict(key: 45, character: plain("n"), flags: [], isDown: false, isRepeat: false), .hold, "抬起跟着存")
    equal(down(&f, 36, "\r"), .swallow, "浮条还没出来时的回车吃掉")
    equal(down(&f, 48, "\t", .maskCommand), .pass, "随时能用 ⌘Tab 切走")
    f.stopHolding()
    equal(down(&f, 4, "h"), .pass, "放开后不再接管，等重新准备好")

    var g = TypingFilter()
    equal(down(&g, 36, "\r"), .returned, "单独按回车")
    _ = down(&g, 45, "n")
    equal(down(&g, 36, "\r"), .pass, "打着拼音按回车是上屏")
    equal(down(&g, 36, "\r"), .returned, "再按才是发送")
    _ = down(&g, 45, "n"); _ = down(&g, 49, " ")
    equal(down(&g, 36, "\r"), .returned, "空格选词后回车")
    equal(down(&g, 36, "\r", .maskShift), .pass, "⇧↩ 换行不算")
    _ = down(&g, 45, "n")
    equal(down(&g, 53, "\u{1B}"), .escaped, "esc 退出搜索")
    equal(down(&g, 36, "\r"), .returned, "esc 取消拼音后，回车是单独的")

    var h = TypingFilter(); h.isArmed = false
    _ = down(&h, 45, "n"); h.isArmed = true
    equal(down(&h, 34, "i"), .pass, "词打到一半不接管")
    _ = down(&h, 49, " ")
    equal(down(&h, 45, "n"), .start, "选完词，下个词就出来")
    h.stopHolding(); h.isArmed = true
    _ = down(&h, 45, "N", .maskShift)
    equal(down(&h, 34, "i"), .pass, "大写开头的词也不劈开")
    _ = down(&h, 51, "\u{7F}"); _ = down(&h, 51, "\u{7F}")
    h.filled()
    equal(down(&h, 45, "n"), .start, "删光后重打就出来")
    equal(h.followsFill, true, "紧接着上一句译文")
    h.stopHolding(); h.isArmed = true; h.filled(); _ = down(&h, 49, " ")
    equal(down(&h, 45, "n"), .start, "填完自己按过空格")
    equal(h.followsFill, false, "不用再补空格")
    h.stopHolding(); h.isArmed = false; _ = down(&h, 45, "n"); h.isArmed = true; h.moved()
    equal(down(&h, 45, "n"), .start, "点了别处，之前打的不作数")

    equal(g.shiftChanged(isDown: true), false, "按下 ⇧")
    equal(g.shiftChanged(isDown: false), true, "单独按一下 ⇧ 是切换中英文")
    g.isArmed = true; _ = g.shiftChanged(isDown: true); _ = g.shiftChanged(isDown: false)
    equal(down(&g, 45, "n"), .pass, "刚切换完，判断出来之前不接管")
    _ = g.shiftChanged(isDown: true); _ = down(&g, 45, "N", .maskShift)
    equal(g.shiftChanged(isDown: false), false, "⇧ 加字母不是切换")
    _ = g.shiftChanged(isDown: true, withOthers: true)
    equal(g.shiftChanged(isDown: false, withOthers: true), false, "先按 ⌃ 再按 ⇧ 是快捷键，不是切换")
    _ = g.shiftChanged(isDown: true); g.otherModifierChanged()
    equal(g.shiftChanged(isDown: false), false, "按着 ⇧ 又按 ⌘，不是切换")
    _ = g.shiftChanged(isDown: true); g.moved()
    equal(g.shiftChanged(isDown: false), false, "按着 ⇧ 点鼠标是选字，不是切换")

    // 补打过按下的键，抬起也要补打，否则系统一直以为它没松开，输入法的 ⇧ 就失灵。
    var t = TypingFilter(); t.isArmed = true
    equal(down(&t, 45, "n"), .start, "存下第一个字母")
    equal(down(&t, 34, "i"), .hold, "存下第二个字母")
    t.stopHolding()
    equal(t.verdict(key: 45, character: plain("n"), flags: [], isDown: false, isRepeat: false), .finish, "补打之后才抬起，抬起也补打")
    equal(t.verdict(key: 45, character: plain("n"), flags: [], isDown: false, isRepeat: false), .pass, "只补一次")
    equal(t.takeTyped(), [34], "不再监听时，还按着的键交出去补抬起")
    equal(t.takeTyped(), [], "只交一次")
    t.holdAgain(stillDown: [31])
    equal(t.verdict(key: 31, character: plain("o"), flags: [], isDown: false, isRepeat: false), .hold, "收回来重打时还按着的键，抬起也跟着重打")
    t.stopHolding()
    equal(down(&t, 0, "a"), .pass, "没接管的键")
    equal(t.verdict(key: 0, character: plain("a"), flags: [], isDown: false, isRepeat: false), .pass, "没补打过的，抬起照常放行")

    equal(CaretLocator.usable(CGRect(x: 1543, y: 835, width: 0, height: 28), mainDisplayHeight: 982), CGRect(x: 1543, y: 119, width: 0, height: 28), "光标坐标换算")
    equal(CaretLocator.usable(CGRect(x: 0, y: 982, width: 0, height: 0), mainDisplayHeight: 982), nil, "零高度的假光标不用")
    // 名字固定：系统删不干净偏好文件，每次换名字会越留越多。
    let suite = "yitiao.dryrun", store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let memory = CaretMemory(defaults: store), chat = CGRect(x: 0, y: 0, width: 1500, height: 940)
    equal(memory.caret(app: "com.tencent.xinWeChat", window: chat), CaretMemory.weChatGuess(chat), "微信先按布局估")
    memory.learn(candidates: CGRect(x: 400, y: 40, width: 300, height: 76), window: chat, app: "com.tencent.xinWeChat")
    equal(memory.caret(app: "com.tencent.xinWeChat", window: chat.offsetBy(dx: 10, dy: 20)), CGRect(x: 410, y: 140, width: 0, height: 20), "记住候选窗位置，窗口移动了跟着走")
    equal(memory.caret(app: "other", window: chat), nil, "没学过的软件不瞎猜")

    let event = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: true)!
    let copy = TypingTap.marked(event)
    equal(copy?.getIntegerValueField(.eventSourceUserData), Stroke.mark, "补打的按键带着标记，不会又叫出一次浮条")
    equal(copy?.getIntegerValueField(.keyboardEventKeycode), 45, "补打的还是同一个键")
    let kept = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: true)!
    kept.flags = .maskShift
    kept.setIntegerValueField(.eventSourceUserData, value: Stroke.replayMark)
    let again = TypingTap.marked(kept)
    equal(again?.getIntegerValueField(.eventSourceUserData), Stroke.mark, "发送期间存过的字，再补打时也认得出是自己放的")
    equal(again?.getIntegerValueField(.keyboardEventKeycode), 45, "换过标记还是同一个键")
    equal(again?.flags.contains(.maskShift), true, "换过标记，⇧ 还在")
    equal(again?.type, .keyDown, "换过标记还是按下")

    // 浮条刚接过键盘时，最新的字母先留着。n=45 i=34 空格=49 退格=51
    // 用独立的来源，此刻真按着 ⌃ 也不会让字母变成控制字符。
    let clean = CGEventSource(stateID: .privateState)
    func keys(_ list: [(CGKeyCode, Bool)]) -> [CGEvent] { list.compactMap { CGEvent(keyboardEventSource: clean, virtualKey: $0.0, keyDown: $0.1) } }
    equal(TypingTap.countBeforeLastLetter(keys([(45, true), (45, false), (34, true), (34, false)])), 2, "放出前面的，留下最后一个字母")
    equal(TypingTap.countBeforeLastLetter(keys([(45, true), (34, true), (45, false), (49, true), (49, false)])), 1, "选词的空格跟着字母一起留")
    equal(TypingTap.countBeforeLastLetter(keys([(45, true), (34, true), (51, true)])), 1, "退格也跟着字母")
    equal(TypingTap.countBeforeLastLetter(keys([(45, true)])), 0, "只有一个字母时先不放")
    equal(TypingTap.countBeforeLastLetter(keys([(45, false), (49, true)])), 2, "没有字母就全放")
    equal(TypingTap.countBeforeLastLetter([]), 0, "什么都没存")

    equal(AutoOpener.allows(role: nil, subrole: nil), true, "微信什么都不说，当作在打字")
    equal(AutoOpener.allows(role: "AXTextField", subrole: "AXSearchField"), false, "搜索框不打开")
    equal(AutoOpener.allows(role: "AXTextField", subrole: "AXSecureTextField"), false, "密码框不打开")
    equal(AutoOpener.allows(role: "AXTable", subrole: nil), false, "光标在列表里不打开")
    equal(AutoOpener.allows(role: "AXTextArea", subrole: nil), true, "输入框打开")
    let window = CGRect(x: 100, y: 100, width: 900, height: 700)
    equal(AutoOpener.inWeChatSearch(CGPoint(x: 200, y: 770), window: window), true, "点在微信左上角的搜索框")
    equal(AutoOpener.inWeChatSearch(CGPoint(x: 700, y: 150), window: window), false, "点在聊天输入框")
  }

  private func typingHold() async {
    let now = ContinuousClock.now
    var f = ReturnKeyFilter(releaseAt: now + .seconds(1), mode: .holdTyping)
    equal(f.verdict(key: 45, isDown: false, isRepeat: false, isShortcut: false, at: now), .pass, "之前就按着的键，抬起放行")
    equal(f.verdict(key: 45, isDown: true, isRepeat: false, isShortcut: false, at: now), .hold, "打的字存下")
    equal(f.verdict(key: 45, isDown: false, isRepeat: false, isShortcut: false, at: now), .hold, "它的抬起也存下")
    equal(f.verdict(key: 36, isDown: true, isRepeat: false, isShortcut: false, at: now), .swallow, "连按的回车吃掉，不补打")
    equal(f.verdict(key: 48, isDown: true, isRepeat: false, isShortcut: true, at: now), .pass, "⌘Tab 放行")
    equal(f.verdict(key: 45, isDown: true, isRepeat: false, isShortcut: false, at: now + .seconds(2)), .pass, "到时间就放行")
    var g = ReturnKeyFilter(releaseAt: now + .seconds(1))
    equal(g.verdict(key: 45, isDown: true, isRepeat: false, isShortcut: false, at: now), .pass, "只填入时打字照常放行")
  }

  /// 看过译文后紧接着再按回车，是要发送：不能吃掉，也不能抢在译文前面。
  private func queuedReturn() async {
    let now = ContinuousClock.now
    func press(_ f: inout ReturnKeyFilter, _ key: Int64, down: Bool = true, again: Bool = false, _ ms: Int = 200) -> ReturnKeyFilter.Verdict {
      f.verdict(key: key, isDown: down, isRepeat: again, isShortcut: false, at: now + .milliseconds(ms))
    }
    var f = ReturnKeyFilter(releaseAt: now + .seconds(1), held: [36], mode: .queue, bounceUntil: now + .milliseconds(80))
    equal(press(&f, 36, again: true, 100), .swallow, "第一下还按着，连发吃掉")
    equal(press(&f, 45, 100), .pass, "没按第二下回车时，打字照常")
    equal(press(&f, 36, down: false, 120), .pass, "第一下的抬起放行，否则系统会把第二下也送给译条")
    equal(f.held, [], "放行后不再算按着")
    equal(press(&f, 36), .hold, "第二下存起来")
    equal(press(&f, 36, down: false), .hold, "它的抬起也存着")
    equal(press(&f, 45), .hold, "后面打的字排在它后面")
    equal(press(&f, 36, 300), .swallow, "多按几下只算一次")
    var g = ReturnKeyFilter(releaseAt: now + .seconds(1), mode: .queue, bounceUntil: now + .milliseconds(80))
    equal(press(&g, 36, 30), .swallow, "按键抖动不算又按一次")
    equal(press(&g, 36, down: false, 40), .swallow, "没放行的按下，抬起也不放行")
    // 补打完才抬起。
    var slow = ReturnKeyFilter(releaseAt: now + .seconds(1), mode: .queue)
    equal(press(&slow, 36), .hold, "存一次回车"); equal(press(&slow, 45), .hold, "存后面的字")
    slow.holdsTyping = false; slow.releaseAt = now
    equal(press(&slow, 36, down: false), .finish, "回车补打之后才抬起，抬起也补打")
    equal(slow.typed, [45], "还等着这个键抬起")
    slow.forget([45])
    equal(press(&slow, 45, down: false), .pass, "按下没补打出去的，抬起照常放行")
    for mode in [ReturnMode.swallow, .holdTyping] {
      var h = ReturnKeyFilter(releaseAt: now + .seconds(1), held: [36], mode: mode)
      equal(press(&h, 36, down: false), .pass, "\(mode)：第一下的抬起都要放行")
      equal(press(&h, 36), .swallow, "\(mode)：再按的吃掉"); equal(press(&h, 36, down: false), .swallow, "\(mode)：它的抬起也吃掉")
    }
    var late = ReturnKeyFilter(releaseAt: now + .seconds(1), held: [36], mode: .queue)
    equal(press(&late, 36, down: false, 1500), .pass, "按住很久才松开，也放行"); equal(press(&late, 36, 1600), .pass, "之后再按照常")

    let rig = Rig()
    equal(await rig.fill("Hello", reviewed: true).0, .filled, "填入")
    equal(rig.returns.last?.mode, .queue, "看过译文，回车存着")
    equal(rig.returns.last?.replays, 0, "译文进框之前不补")
    await sleep(150)
    equal(rig.returns.last?.replays, 1, "进框后补上")
    equal(rig.returns.last?.calls, [], "没有另外放开")
    let away = Rig()
    _ = await away.fill("Hello", reviewed: true); away.front = 1; await sleep(150)
    equal(away.returns.last?.replays, 0, "切走了就不补"); equal(away.returns.last?.released, .zero, "直接放开")
    let failed = Rig(); failed.ignoresPaste = true
    equal(await failed.fill("Hello", reviewed: true).0, .notConsumed, "没填进去")
    equal(failed.returns.last?.replays, 0, "没填进去就不能按回车，否则会把旧草稿发出去")
  }

  private func restores() async {
    let rig = Rig()
    let start = ContinuousClock.now
    _ = await rig.fill("Hello")
    expect(rig.clipboard != rig.original, "返回时还没恢复")
    await rig.untilRestored()
    let took = start.duration(to: .now).ms
    equal(rig.clipboard, rig.original, "多个条目、图片、自定义类型、保密标记都原样恢复")
    expect(took >= 1000 && took < 1600, "粘贴 1 秒后才恢复", "\(took) ms")

    let twice = Rig()
    _ = await twice.fill("A")
    await sleep(400)
    _ = await twice.fill("B")
    await sleep(800)
    expect(twice.clipboard != twice.original, "第一次的恢复不会冲掉第二次的译文")
    await twice.untilRestored()
    equal(twice.text, "AB", "连续两次填入的文字")
    equal(twice.clipboard, twice.original, "连续两次填入后恢复成最初的内容")

    let together = Rig()
    async let a = together.fill("A"), b = together.fill("B")
    _ = await (a, b)
    await together.untilRestored()
    equal(together.text.sorted(), ["A", "B"], "同时发起两次也排队执行")
    equal(together.clipboard, together.original, "同时发起两次后恢复")

    let user = Rig()
    _ = await user.fill("Hello")
    user.pasteboard.clearContents()
    user.pasteboard.setString("用户新复制的", forType: .string)
    await sleep(1300)
    equal(user.pasteboard.string(forType: .string), "用户新复制的", "期间复制了新内容就不恢复")

    let abandoned = Rig()
    _ = await abandoned.fill("A")
    abandoned.front = 1
    equal(await abandoned.fill("B").0, .targetChanged, "第二次填入时窗口变了")
    await abandoned.untilRestored()
    equal(abandoned.clipboard, abandoned.original, "第二次没填成，第一次欠的仍会恢复")

    let copied = Rig()
    _ = await copied.fill("A")
    copied.bridge.copy("留给用户")
    await sleep(1300)
    equal(copied.pasteboard.string(forType: .string), "留给用户", "copy 的内容不会被恢复冲掉")

    let empty = Rig(clipboard: ClipboardSnapshot(items: []))
    _ = await empty.fill("A")
    await sleep(1300)
    equal(empty.pasteboard.types ?? [], [], "原来是空的就恢复成空的")
  }

  private func fillFailures() async {
    let deaf = Rig()
    deaf.ignoresPaste = true
    let result = await deaf.fill("Hello")
    equal(result.0, .notConsumed, "没人来取")
    expect(result.1 >= 1900 && result.1 <= 2150, "最多等 2 秒", "\(result.1) ms")
    equal(deaf.returns.map(\.released), [.milliseconds(300)], "超时后多拦 0.3 秒，等浮条拿回键盘")
    await sleep(1200)
    equal(deaf.pasteboard.string(forType: .string), "Hello", "没取走就不恢复，免得迟到的粘贴贴进旧内容")

    let away = Rig()
    away.front = 1
    equal(await away.fill("Hello").0, .targetChanged, "一开始就不在目标窗口")
    equal(away.strokes, [], "窗口变了不发任何按键")
    equal(away.clipboard, away.original, "窗口变了不碰剪贴板")
    equal(away.returns.map(\.released), [.zero], "窗口变了立刻放开回车")

    let mid = Rig(text: "原文")
    mid.onStroke = { if $0 == .selectAll { mid.front = 1 } }
    equal(await mid.fill("Hello", replacingAll: true).0, .targetChanged, "全选之后窗口变了")
    equal(mid.strokes, [.selectAll], "不再粘贴")
    equal(mid.clipboard, mid.original, "剪贴板没动过")

    let late = Rig()
    late.latency = .milliseconds(300)
    late.onStroke = { if $0 == .paste { late.front = 1 } }
    equal(await late.fill("Hello").0, .filled, "粘贴之后才切走，译文仍被取走")
    equal(late.returns.first?.calls, [.zero, .zero], "切走后不再吞用户在别处按的回车")

    let noTrust = Rig()
    noTrust.trusted = false
    equal(await noTrust.fill("Hello").0, .needsPermission, "没有权限")
    equal(noTrust.returns.count, 0, "没有权限时不尝试拦键")
    equal(await noTrust.bridge.bringIn(from: noTrust.target), .needsPermission, "没有权限不能带入")
    equal(noTrust.strokes, [], "没有权限不发按键")

    let noTap = Rig()
    noTap.canBlock = false
    equal(await noTap.fill("Hello").0, .needsPermission, "拦不住回车就不填")
    equal(noTap.strokes, [], "拦不住回车时不发按键")
  }

  private func readiness() async {
    let bar = Rig()
    bar.barHasKeyboard = true
    after(200) { bar.barHasKeyboard = false }
    var result = await bar.fill("Hello")
    equal(result.0, .filled, "浮条晚一点才放开键盘")
    expect((bar.strokeTimes.first ?? 0) >= 230, "放开后再稳 30 毫秒才发", "\(bar.strokeTimes) ms")

    let keys = Rig()
    keys.modifiers = [.maskControl, .maskShift]
    after(300) { keys.modifiers = [] }
    result = await keys.fill("Hello")
    equal(result.0, .filled, "等用户松开快捷键")
    expect((keys.strokeTimes.first ?? 0) >= 330, "松开后才发", "\(keys.strokeTimes) ms")

    let stuck = Rig()
    stuck.modifiers = [.maskCommand]
    result = await stuck.fill("Hello")
    equal(result.0, .notConsumed, "一直不松手")
    expect(result.1 < 1200, "等修饰键有上限", "\(result.1) ms")
    equal(stuck.strokes, [], "没松手就不发")
    equal(stuck.clipboard, stuck.original, "没松手不碰剪贴板")

    let own = Rig()
    own.front = ProcessInfo.processInfo.processIdentifier
    equal(await own.fill("Hello").0, .filled, "本程序被推到前台时把焦点让回去")
    equal(own.activated, [own.target.pid], "只让一次")
  }

  private func denied() async {
    let rig = Rig(text: "原文")
    rig.behavior = .alwaysDeny
    equal(await rig.fill("Hello", replacingAll: true).0, .filled, "始终拒绝时照样能填入")
    equal(rig.text, "Hello", "始终拒绝时的文字")
    await sleep(1200)
    equal(rig.pasteboard.string(forType: .string), "Hello", "存不了旧内容，就把译文留在剪贴板里")
    let before = rig.pasteboard.changeCount, sent = rig.strokes.count
    equal(await rig.bridge.bringIn(from: rig.target), .clipboardDenied, "始终拒绝时不能带入")
    equal(rig.pasteboard.changeCount, before, "不能带入时不碰剪贴板")
    equal(rig.strokes.count, sent, "不能带入时不发按键")
  }

  // MARK: 带入

  private func bringIns() async {
    func check(_ what: String, _ want: BringInResult, write: ((NSPasteboard) -> Void)?) async {
      let rig = Rig(text: "x")
      rig.writeCopy = write
      let start = ContinuousClock.now
      equal(await rig.bridge.bringIn(from: rig.target), want, what)
      expect(start.duration(to: .now).ms < 1600, "\(what)：不久等", "\(start.duration(to: .now).ms) ms")
      if want == .nothing {
        equal(rig.strokes, [.selectAll, .copy, .moveRight], "\(what)：取消全选")
      } else {
        equal(rig.strokes, [.selectAll, .copy], "\(what)：保持全选")
      }
      equal(rig.clipboard, rig.original, "\(what)：剪贴板已恢复")
    }
    let late = Rig(text: "用户的草稿")
    late.latency = .milliseconds(1500)
    equal(await late.bridge.bringIn(from: late.target), .nothing, "目标软件太慢，没取到")
    // 用户接着在浮条里打字，这几秒里慢的软件会把手上的按键处理完。
    await late.idle()
    late.latency = .milliseconds(20)
    equal(await late.fill("New").0, .filled, "没取到之后照常填入")
    await late.idle()
    equal(late.text, "用户的草稿New", "没取到之后再填入，草稿还在")

    let png = Rig.png, plain = "明天下午的会\n改到周四"
    let rich = NSAttributedString(string: plain)
    let all = NSRange(location: 0, length: rich.length)
    let rtf = try! rich.data(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    func put(_ pasteboard: NSPasteboard, _ parts: [(NSPasteboard.PasteboardType, Data)]) {
      let item = NSPasteboardItem()
      for (type, data) in parts { item.setData(data, forType: type) }
      pasteboard.clearContents()
      pasteboard.writeObjects([item])
    }
    func utf8(_ s: String) -> Data { Data(s.utf8) }

    await check("纯文字", .text(plain)) { put($0, [(.string, utf8(plain))]) }
    await check("文字附带 RTF、HTML、私有类型", .text(plain)) {
      put($0, [(.rtf, rtf), (.html, utf8("<p>明天下午的会<br>改到周四</p>")), (.string, utf8(plain)), (.init("com.tencent.private"), utf8("?"))])
    }
    await check("没有附件的 RTFD", .text(plain)) { put($0, [(.rtfd, rich.rtfd(from: all)!), (.string, utf8(plain))]) }
    await check("什么都没复制到", .nothing, write: nil)
    await check("空字符串", .nothing) { put($0, [(.string, Data())]) }
    await check("图片", .hasAttachments(nil)) { put($0, [(.png, png)]) }
    await check("文字加图片", .hasAttachments("看这个")) { put($0, [(.string, utf8("看这个\u{FFFC}")), (.tiff, png)]) }
    await check("文件", .hasAttachments("a.txt")) { put($0, [(.fileURL, utf8("file:///tmp/a.txt")), (.string, utf8("a.txt"))]) }
    await check("网页编辑框里的图片", .hasAttachments("看")) { put($0, [(.html, utf8("看<IMG src='x'>")), (.string, utf8("看"))]) }
    await check("只有不认识的类型", .hasAttachments(nil)) { put($0, [(.init("com.tencent.private"), utf8("?"))]) }
    let mixed = NSMutableAttributedString(string: "看")
    let wrapper = FileWrapper(regularFileWithContents: png)
    wrapper.preferredFilename = "a.png"
    mixed.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
    let rtfd = mixed.rtfd(from: NSRange(location: 0, length: mixed.length))!
    await check("RTFD 里有图片", .hasAttachments("看")) { put($0, [(.rtfd, rtfd), (.string, utf8("看"))]) }
    await check("先清空、过一会儿才写入", .text(plain)) { pasteboard in
      pasteboard.clearContents()
      after(60) { pasteboard.setString(plain, forType: .string) }
    }

    let early = Rig(text: "x")
    early.onStroke = { if $0 == .selectAll { early.front = 1 } }
    equal(await early.bridge.bringIn(from: early.target), .targetChanged, "全选之后窗口变了")
    equal(early.strokes, [.selectAll], "全选之后窗口变了：不再复制")
    equal(early.clipboard, early.original, "全选之后窗口变了：剪贴板没动过")

    let away = Rig(text: "x")
    away.onStroke = { if $0 == .copy { away.front = 1 } }
    equal(await away.bridge.bringIn(from: away.target), .targetChanged, "复制时窗口变了")
    equal(away.clipboard, away.original, "复制时窗口变了：剪贴板已恢复")

    let flow = Rig(text: "中文")
    _ = await flow.fill("先填一句", replacingAll: true)
    equal(await flow.bridge.bringIn(from: flow.target), .text("先填一句"), "刚填完马上带入")
    equal(flow.clipboard, flow.original, "刚填完马上带入：恢复的是最初的内容，不是译文")
  }

  private func collapse() async {
    let rig = Rig(text: "原文")
    await rig.bridge.collapseSelection(in: rig.target)
    equal(rig.strokes, [.moveRight], "按一次右方向键")
    rig.front = 1
    await rig.bridge.collapseSelection(in: rig.target)
    equal(rig.strokes.count, 1, "窗口变了不发按键")
  }
}

/// 一个假的目标软件，加上接在它身上的 bridge。
private final class Rig {
  let pasteboard = NSPasteboard.withUniqueName()
  let target: Target
  /// 终端里：框里的字之前是什么、空框时光标后面的灰字、多少个字折一行。
  var prompt = "上一条回答\n────\n❯\u{A0}", placeholder = "", wrap = 40, below = "\n────\n  状态栏"
  let original: ClipboardSnapshot
  private(set) var bridge: SystemFieldBridge!

  var text: String
  var selected = false
  var latency: Duration = .milliseconds(20)
  var ignoresPaste = false
  /// 有的用户把发送键改成了 ⌘↩，回车只换行。
  var returnIsNewline = false
  var ignoresClear = false
  /// 终端里框中的字实际画成什么样，比如长文折叠成一个标记。
  var draws: (String) -> String = { $0 }
  /// 终端忙，头几次问它都答不上来。
  var blindLooks = 0
  private(set) var notes: [String] = []
  var alters: ((String) -> String)?
  private(set) var sent: [String] = []
  var writeCopy: ((NSPasteboard) -> Void)?
  var onStroke: ((Stroke) -> Void)?

  var front: pid_t? = 4242
  var trusted = true, canBlock = true, barHasKeyboard = false
  var modifiers: CGEventFlags = []
  var behavior = NSPasteboard.AccessBehavior.alwaysAllow

  private(set) var strokes: [Stroke] = []
  private(set) var strokeTimes: [Int] = []
  private(set) var activated: [pid_t] = []
  private(set) var returns: [FakeReturns] = []
  private var started = ContinuousClock.now
  private var work: Task<Void, Never>?

  static let png: Data = {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return image.representation(using: .png, properties: [:])!
  }()

  /// 默认的“用户原有内容”：两个条目，含图片、自定义类型和空的保密标记。
  static let rich = ClipboardSnapshot(items: [
    [.init(type: .png, data: png), .init(type: .init("com.example.custom"), data: Data([0, 1, 2, 255]))],
    [.init(type: .string, data: Data("用户原来复制的".utf8)), .init(type: .concealed, data: Data())],
  ])

  init(text: String = "", clipboard: ClipboardSnapshot = Rig.rich, app: String = "test") {
    self.text = text
    target = Target(pid: 4242, bundleID: app, name: "假目标", windowFrame: nil)
    original = clipboard
    clipboard.write(to: pasteboard)
    // 像真软件一样，框是空的就什么也复制不到。
    writeCopy = { [unowned self] in guard !self.text.isEmpty else { return }; $0.clearContents(); $0.setString(self.text, forType: .string) }
    let port = SystemPort(
      isTrusted: { [unowned self] in trusted }, frontmostPID: { [unowned self] in front },
      hasOwnKeyWindow: { [unowned self] in barHasKeyboard }, heldModifiers: { [unowned self] in modifiers },
      activate: { [unowned self] in activated.append($0); front = $0 }, press: { [unowned self] in press($0, $1) },
      blockReturns: { [unowned self] _, mode in
        guard canBlock else { return nil }
        returns.append(FakeReturns(mode: mode))
        return returns.last
      },
      terminalText: { [unowned self] _, _ in
        if blindLooks > 0 { blindLooks -= 1; return nil }
        var lines: [String] = [], rest = Substring(draws(self.text))
        while !rest.isEmpty { lines.append(String(rest.prefix(wrap))); rest = rest.dropFirst(wrap) }
        return .init(before: prompt + lines.joined(separator: "\n  "), after: (self.text.isEmpty ? placeholder : "") + below)
      },
      note: { [unowned self] in notes.append($0) })
    bridge = SystemFieldBridge(pasteboard: pasteboard, port: port, accessBehavior: { [unowned self] in behavior })
  }

  isolated deinit { pasteboard.releaseGlobally() }

  var clipboard: ClipboardSnapshot? { ClipboardSnapshot.take(from: pasteboard) }

  func fill(_ text: String, replacingAll: Bool = false, erasing: Int = 0, sending: Bool = false, reviewed: Bool = false) async -> (FillResult, Int) {
    started = .now
    let start = started
    let result = await bridge.fill(text, into: target, replacingAll: replacingAll, erasing: erasing, sending: sending, reviewed: reviewed)
    let ms = start.duration(to: .now).ms
    await idle()
    return (result, ms)
  }

  /// 等假目标处理完手上的按键。
  func idle() async { if !ignoresPaste { await work?.value } }

  /// 只看 changeCount 等恢复。直接读内容会触发延迟提供，算成“被取走”。
  func untilRestored() async {
    let count = pasteboard.changeCount
    for _ in 0..<250 where pasteboard.changeCount == count { await sleep(10) }
  }

  private func press(_ stroke: Stroke, _ pid: pid_t) -> Bool {
    precondition(pid == target.pid)
    strokes.append(stroke)
    strokeTimes.append(started.duration(to: .now).ms)
    onStroke?(stroke)
    work = Task { [previous = work, latency] in
      await previous?.value
      try? await Task.sleep(for: latency)
      handle(stroke)
    }
    return true
  }

  private func handle(_ stroke: Stroke) {
    switch stroke {
    case .selectAll: selected = true
    case .moveRight: selected = false
    case .deleteBackward: if !text.isEmpty { text.removeLast() }
    case .clearLine:
      guard !ignoresClear else { return }
      if text.last == "\n" { text.removeLast() } else { while let last = text.last, last != "\n" { text.removeLast() } }
    case .send:
      if returnIsNewline { text += "\n" } else { sent.append(text); text = "" }
    case .copy: writeCopy?(pasteboard)
    case .paste:
      guard !ignoresPaste, let new = pasteboard.string(forType: .string) else { return }
      text = selected ? new : text + new
      if let alters { text = alters(text) }
      selected = false
    }
  }
}

private final class FakeReturns: ReturnBlocking {
  private(set) var calls: [Duration] = []
  var released: Duration? { calls.last }
  let mode: ReturnMode
  private(set) var replays = 0
  init(mode: ReturnMode) { self.mode = mode }
  func release(after: Duration) { calls.append(after) }
  func replay() { replays += 1 }
}

func sleep(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

private func after(_ ms: Int, _ body: @escaping () -> Void) {
  Task { await sleep(ms); body() }
}

extension Duration {
  var ms: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
