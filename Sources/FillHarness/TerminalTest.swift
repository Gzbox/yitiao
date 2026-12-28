import AppKit
import ApplicationServices
import YiTiaoCore
import YiTiaoPlatform
import YiTiaoUI

/// 开一个新的 iTerm2 窗口，里面跑一个像 AI 对话框那样的小程序，用真浮条直接发送。只动自己开的窗口。
/// 也可以换成真的对话程序：--command "claude"，这时只发 /help 这类不花钱的本地命令。
final class TerminalTest {
  private final class EchoTranslator: Translator {
    func translate(_ text: String, to language: TargetLanguage) async throws -> String { text }
    func offerDownload(for language: TargetLanguage) {}
  }
  private static let app = "com.googlecode.iterm2"
  private let count: Int, command: String?, texts: [String]
  private let folder = FileManager.default.temporaryDirectory.appending(path: "yitiao-terminal-\(getpid())")
  private var received: URL { folder.appending(path: "received") }

  init(count: Int, command: String?, texts: [String]) {
    self.count = count; self.command = command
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
    let chat = "#!/bin/bash\nclear; echo '上一条回答'\nwhile IFS= read -r -e -p '❯ ' line; do printf '%s\\n' \"$line\" >> '\(received.path)'; done\n"
    try? chat.write(to: script, atomically: true, encoding: .utf8)
    let run = command.map { "/bin/zsh -lic '\($0)'" } ?? "/bin/bash \(script.path)"
    guard let window = tell("create window with default profile command \"\(run)\"\nreturn id of current window") else { print("开不了 iTerm2 窗口"); return 2 }
    defer {
      _ = tell("close (first window whose id is \(window))")
      before?.activate()
    }
    makeFrontmost(terminal.processIdentifier)
    await sleep(command == nil ? 1200 : 6000)

    let bridge = SystemFieldBridge(), session = BarSession(bridge: bridge, translator: EchoTranslator()), bar = BarPanelController(session: session)
    session.presenter = bar
    session.rules.apps = [AppRule(id: Self.app, sends: true)]
    var failures: [String] = [], times: [Int] = [], gone: [Int] = []
    for round in 0..<count {
      for text in texts {
        let front = NSWorkspace.shared.frontmostApplication, current = tell("return id of current window")
        guard front?.processIdentifier == terminal.processIdentifier, current == window, !someoneIsHere() else {
          print("被打断：最前面是 \(front?.localizedName ?? "?")，窗口 \(current ?? "?")（自己开的是 \(window)），有人在用 \(someoneIsHere())")
          return 3
        }
        session.hotkeyPressed()
        await sleep(300)
        session.textChanged(text, composing: false)
        for _ in 0..<100 where !session.isFresh { await sleep(10) }
        let already = lines().count, start = ContinuousClock.now
        var sent: Int?, hidden: Int?, notice: String?
        session.returnPressed()
        while start.duration(to: .now) < .seconds(3), sent == nil || hidden == nil {
          if sent == nil, command == nil ? lines().count > already : session.phase == .closed { sent = start.duration(to: .now).ms }
          if hidden == nil, bar.shownFrame == nil { hidden = start.duration(to: .now).ms }
          if let text = session.notice?.text { notice = text; break }
          await sleep(2)
        }
        let got = command == nil ? lines().last : text
        if let sent, let hidden, got == text, notice == nil { times.append(sent); gone.append(hidden) } else {
          failures.append("第 \(round + 1) 轮“\(text.prefix(20))…”：\(notice ?? "收到“\(got ?? "无")”")")
          print("  ✗ \(failures.last!)")
        }
        await sleep(1300)
        if session.phase != .closed { session.close() }
      }
    }
    bridge.finish()
    users?.write(to: .general)
    print("终端直接发送：成功 \(times.count) 次，失败 \(failures.count) 次；按回车到发出 \(times.sorted()) 毫秒，到浮条淡完 \(gone.sorted()) 毫秒")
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
