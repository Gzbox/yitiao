import AppKit
import ApplicationServices
import YiTiaoCore
import YiTiaoPlatform
import YiTiaoUI

/// 开一个新的 iTerm2 窗口，里面跑一个像 AI 对话框那样的小程序，用真浮条直接发送。只动自己开的窗口。
/// 也可以换成真的对话程序：--command "claude"，这时只发 /help 这类不花钱的本地命令。
final class TerminalTest {
  private final class EchoTranslator: Translator {
    /// 不为 nil 时，不管原文是什么都译成它。
    var fixed: String?
    func translate(_ text: String, to language: TargetLanguage) async throws -> String { fixed ?? text }
    func offerDownload(for language: TargetLanguage) {}
  }
  private static let app = "com.googlecode.iterm2"
  private let count: Int, command: String?, texts: [String]
  /// 打开浮条之前，先在终端里打好的字；bringsIn 表示连按两次快捷键把它带进来换掉。
  private let typed: String?, bringsIn: Bool
  /// 提示符照普通命令行的样子来，这时不该发送。
  private let isShell: Bool
  /// 先让对方提问，在“自己写答案”那一行里填。
  private let isAnswer: Bool
  private let folder = FileManager.default.temporaryDirectory.appending(path: "yitiao-terminal-\(getpid())")
  private var received: URL { folder.appending(path: "received") }

  init(count: Int, command: String?, texts: [String], typed: String?, bringsIn: Bool, isShell: Bool, isAnswer: Bool = false) {
    self.count = count; self.command = command; self.typed = typed; self.bringsIn = bringsIn; self.isShell = isShell; self.isAnswer = isAnswer
    self.texts = texts.isEmpty ? [
      "Hello there", "Could we move tomorrow’s meeting to Thursday?",
      "I have to make an unplanned trip to Shanghai and won’t be back until Wednesday evening, and two of the documents are still missing, so I’m worried I wouldn’t be able to explain things properly in the meeting.",
    ] : texts
  }

  func run() async -> Int32 {
    guard AXIsProcessTrusted() else { print("没有辅助功能权限，没法测"); return 2 }
    _ = someoneIsHere()
    guard let terminal = NSRunningApplication.runningApplications(withBundleIdentifier: Self.app).first else { print("iTerm2 没开"); return 2 }
    let before = NSWorkspace.shared.frontmostApplication, users = ClipboardSnapshot.take(from: .general)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appending(path: "chat.sh")
    let chat = "#!/bin/bash\nexport LC_ALL=zh_CN.UTF-8\nclear; echo '上一条回答'\nwhile IFS= read -r -e -p '❯\(isShell ? " " : "\u{A0}")' line; do printf '%s\\n' \"$line\" >> '\(received.path)'; done\n"
    try? chat.write(to: script, atomically: true, encoding: .utf8)
    let run = command.map { "/bin/zsh -lic '\($0)'" } ?? "/bin/bash \(script.path)"
    guard let window = tell("create window with default profile command \"\(run)\"\nreturn id of current window") else { print("开不了 iTerm2 窗口"); return 2 }
    defer {
      _ = tell("close (first window whose id is \(window))")
      before?.activate()
    }
    makeFrontmost(terminal.processIdentifier)
    await sleep(command == nil ? 1200 : 6000)

    let bridge = SystemFieldBridge(), translator = EchoTranslator(), session = BarSession(bridge: bridge, translator: translator), bar = BarPanelController(session: session)
    session.presenter = bar
    session.rules.apps = [AppRule(id: Self.app, sends: true)]
    var notice: String?
    session.onNotSent = { why, _ in notice = why.message }
    var failures: [String] = [], times: [Int] = [], gone: [Int] = []
    for round in 0..<count {
      for text in texts {
        let front = NSWorkspace.shared.frontmostApplication, current = tell("return id of current window")
        guard front?.processIdentifier == terminal.processIdentifier, current == window, !someoneIsHere() else {
          print("被打断：最前面是 \(front?.localizedName ?? "?")，窗口 \(current ?? "?")（自己开的是 \(window)），有人在用 \(someoneIsHere())")
          return 3
        }
        if isAnswer {
          _ = tell("tell current session of current window to write text \"问我\" newline NO"); await sleep(400)
          _ = tell("tell current session of current window to write text (ASCII character 13) newline NO"); await sleep(3000)
          for _ in 0..<2 { _ = tell("tell current session of current window to write text ((ASCII character 27) & \"[B\") newline NO"); await sleep(300) }
        }
        if let typed {
          _ = tell("tell current session of current window to write text \"\(typed)\" newline NO")
          await sleep(500)
        }
        session.hotkeyPressed()
        await sleep(300)
        var brought = true
        if bringsIn {
          translator.fixed = text
          session.hotkeyPressed()
          for _ in 0..<100 where session.original.isEmpty && session.notice == nil { await sleep(10) }
          brought = session.original == typed
          if !brought { print("  带入的不对：\(session.original) \(session.notice?.text ?? "")") }
        } else { session.textChanged(text, composing: false) }
        for _ in 0..<100 where !session.isFresh { await sleep(10) }
        let already = lines().count, start = ContinuousClock.now
        var sent: Int?, hidden: Int?
        notice = nil
        session.returnPressed()
        while start.duration(to: .now) < .seconds(3), sent == nil || hidden == nil {
          if sent == nil, command == nil ? lines().count > already : session.phase == .closed { sent = start.duration(to: .now).ms }
          if hidden == nil, bar.shownFrame == nil { hidden = start.duration(to: .now).ms }
          if notice != nil { break }
          if let text = session.notice?.text { notice = text; break }
          await sleep(2)
        }
        let got = command == nil ? lines().last : text, want = bringsIn ? text : (typed ?? "") + text
        if isShell {
          await sleep(300)
          if notice == NotSent.notDialog.message, lines().count == already { times.append(start.duration(to: .now).ms); gone.append(0) }
          else { failures.append("命令行里：\(notice ?? "没有提示")，收到 \(lines().count - already) 句") }
          _ = tell("tell current session of current window to write text (ASCII character 21) newline NO")
        } else if brought, let sent, let hidden, got == (command == nil ? want : text), notice == nil { times.append(sent); gone.append(hidden) } else {
          failures.append("第 \(round + 1) 轮“\(text.prefix(20))…”：\(notice ?? "收到“\(got ?? "无")”")")
          print("  ✗ \(failures.last!)")
        }
        await sleep(1300)
        if session.phase != .closed { session.close() }
      }
    }
    bridge.finish()
    users?.write(to: .general)
    print("\(isShell ? "命令行里不发" : isAnswer ? "回答提问" : bringsIn ? "带入再发送" : typed.map { "先打了“\($0)”" } ?? "终端直接发送")：成功 \(times.count) 次，失败 \(failures.count) 次；按回车到发出 \(times.sorted()) 毫秒，到浮条淡完 \(gone.sorted()) 毫秒")
    return failures.isEmpty ? 0 : 1
  }

  private func lines() -> [String] {
    ((try? String(contentsOf: received, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  private func tell(_ what: String) -> String? {
    var error: NSDictionary?
    let result = NSAppleScript(source: "tell application id \"\(Self.app)\"\n\(what)\nend tell")?.executeAndReturnError(&error)
    if let error { print("iTerm2 没答应：\(error[NSAppleScript.errorMessage] ?? error)"); return nil }
    return result?.stringValue ?? ""
  }
}
