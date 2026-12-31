import AppKit
import YiTiaoPlatform

let usage = """
  用法：FillHarness [--count N] [--scenario all|empty|replace|double-return|fill-then-return|focus-lost|image-clipboard|bring-in]
        FillHarness --auto-open [--count N]    测试“一打字就打开”：真按键、真输入法，在自己的测试窗口里
        FillHarness --terminal [--count N]     在新开的 iTerm2 窗口里测试直接发送
        FillHarness --dry-run    只跑不抢焦点、不发按键、不碰通用剪贴板的检查
  退出码：0 全部通过，1 有失败，2 没法开始，3 被打断
  """

func quit(_ message: String, code: Int32) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(code)
}

var count = 20
/// 没人在电脑前时用：不等人点，自己把测试窗口提到最前面。
var isUnattended = false
/// 自动打开只测其中一部分。
var autoPart = AutoOpenTest.Part.all
var scenarios = Scenario.allCases
var rest = CommandLine.arguments.dropFirst()
var mode = "real"
var argument = ""
var terminalCommand: String?
var terminalTexts: [String] = []
var terminalTyped: String?, bringsIn = false, isShell = false, isAnswer = false
/// “1/3” 表示只跑三份里的第一份，几份可以同时跑。
var part: [Int] = []
while let flag = rest.popFirst() {
  switch flag {
  case "--count":
    guard let n = rest.popFirst().flatMap({ Int($0) }), n > 0 else { quit("--count 后面要跟正整数\n" + usage, code: 2) }
    count = n
  case "--scenario":
    let name = rest.popFirst() ?? ""
    if name == "all" { scenarios = Scenario.allCases; break }
    guard let one = Scenario(rawValue: name) else { quit("没有这个场景：\(name)\n" + usage, code: 2) }
    scenarios = [one]
  case "--dry-run": mode = "dry"
  case "--auto-open": mode = "auto"
  case "--terminal": mode = "terminal"
  case "--command": terminalCommand = rest.popFirst()
  case "--text": terminalTexts += [rest.popFirst() ?? ""]
  // 先在终端里打好这些字；加 --bring-in 就连按两次快捷键把它换成译文；--shell 照普通命令行的样子，不该发送。
  case "--typed": terminalTyped = rest.popFirst()
  case "--bring-in": bringsIn = true
  case "--shell": isShell = true
  // 配合 --command：先说一句“问我”，等对方提问，再移到“自己写答案”那一行。对方要接在本机的假服务上，不花钱。
  case "--answer": isAnswer = true
  case "--unattended": isUnattended = true
  case "--short": autoPart = .short
  case "--send": autoPart = .send
  case "--mixed": autoPart = .mixed
  case "--unaware": autoPart = .unaware
  case "--copying": autoPart = .copying
  case "--unheard": autoPart = .unheard
  case "--part": part = (rest.popFirst() ?? "").split(separator: "/").compactMap { Int($0) }
  // 下面两个由本程序自己拉起子进程时使用。
  case "--target-window": mode = "window"; argument = rest.popFirst() ?? "填入测试窗口"
  case "--read-pasteboard": mode = "read"; argument = rest.popFirst() ?? ""
  case "--help", "-h": print(usage); exit(0)
  default: quit("不认识的参数：\(flag)\n" + usage, code: 2)
  }
}

switch mode {
case "dry":
  guard part.isEmpty || (part.count == 2 && part[0] >= 1 && part[0] <= part[1]) else { quit("--part 的写法是 1/3", code: 2) }
  // 不创建 NSApplication，进程就不会出现在程序坞，也不可能抢焦点。
  Task { exit(await DryRun().run(part: part)) }
  RunLoop.main.run()
case "auto":
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  Task { exit(await AutoOpenTest(count: count, part: autoPart).run()) }
  app.run()
case "terminal":
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  Task { exit(await TerminalTest(count: count, command: terminalCommand, texts: terminalTexts, typed: terminalTyped, bringsIn: bringsIn, isShell: isShell, isAnswer: isAnswer).run()) }
  app.run()
case "read":
  DryRun.printPasteboard(named: argument)
case "window":
  runTargetWindow(title: argument)
default:
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  Task { exit(await Runner(count: count, scenarios: scenarios).run()) }
  app.run()
}
