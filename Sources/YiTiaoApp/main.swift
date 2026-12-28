import AppKit

let arguments = CommandLine.arguments

// 给开发时用，不写进菜单：只读状态，或离屏出图，都不显示界面。
if arguments.contains("--self-check") {
  Task { await SelfCheck.run(); exit(0) }
  dispatchMain()
}
if let flag = arguments.firstIndex(of: "--render-settings"), flag + 1 < arguments.count {
  SettingsSnapshot.render(to: URL(filePath: arguments[flag + 1]))
  exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
