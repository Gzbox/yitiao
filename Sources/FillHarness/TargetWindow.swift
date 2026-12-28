import AppKit

/// 子进程收到的命令，一行一个 JSON。
struct Command: Codable {
  enum Name: String, Codable {
    case reset, state, activate, yield
    /// 像聊天软件那样，按回车就清空。
    case chat
  }
  var name: Name
  var text: String?
  var withImage: Bool?
  var pid: Int32?
}

struct WindowState: Codable {
  var text = ""
  var selectionStart = 0
  var selectionLength = 0
  /// 漏进来的回车按下次数，和没有对应按下的抬起次数。
  var returns = 0
  /// 最近一次按回车时框里的文字。
  var textAtReturn: String?
  /// 按回车的时刻，从开机算起的秒数，两个进程通用。
  var returnedAt: Double?
  /// 按回车时那行字在屏幕上的位置，原点在左下角。
  var lineAtReturn: CGRect?
  var strayUps = 0
  var isKey = false
  /// 正在打拼音，还没选字。
  var isComposing = false
  var frame = CGRect.zero
}

/// 充当“目标软件”的窗口。标准输入收命令，标准输出回状态；父进程一退出就跟着退出。
func runTargetWindow(title: String) -> Never {
  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  let helper = TargetWindow(title: title)
  helper.start()
  app.run()
  exit(0)
}

private final class TargetWindow {
  private let window: NSWindow
  private let view: NSTextView
  private var returns = 0, strayUps = 0, textAtReturn: String?, returnedAt: Double?, lineAtReturn: CGRect?, isChat = false
  private var down: Set<UInt16> = []

  init(title: String) {
    let isDecoy = title.contains("旁边")
    window = NSWindow(contentRect: NSRect(x: isDecoy ? 760 : 200, y: 420, width: 520, height: 260),
                      styleMask: [.titled], backing: .buffered, defer: false)
    window.title = title
    let scroll = NSTextView.scrollableTextView()
    view = scroll.documentView as! NSTextView
    view.isRichText = true
    view.importsGraphics = true
    view.font = .systemFont(ofSize: 15)
    // 自动替换引号、破折号会让文字对不上。
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    window.contentView = scroll
  }

  func start() {
    let menu = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "编辑")
    menu.addItem(item)
    item.submenu = edit
    edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    NSApp.mainMenu = menu
    // 回车只计数，不让它改动文字。
    NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [self] event in
      guard [36, 76].contains(event.keyCode) else { return event }
      if event.type == .keyDown {
        lineAtReturn = view.firstRect(forCharacterRange: NSRange(location: 0, length: view.string.utf16.count), actualRange: nil)
        returns += 1; textAtReturn = view.string; returnedAt = ProcessInfo.processInfo.systemUptime; down.insert(event.keyCode)
        if isChat { view.string = "" }
      }
      else if down.remove(event.keyCode) == nil { strayUps += 1 }
      return nil
    }
    window.orderFront(nil)
    Thread.detachNewThread {
      while let line = readLine() { DispatchQueue.main.async { self.handle(line) } }
      exit(0)
    }
  }

  private func handle(_ line: String) {
    guard let command = try? JSONDecoder().decode(Command.self, from: Data(line.utf8)) else { return }
    switch command.name {
    case .reset:
      let content = NSMutableAttributedString(string: command.text ?? "", attributes: [.font: NSFont.systemFont(ofSize: 15)])
      if command.withImage == true {
        let wrapper = FileWrapper(regularFileWithContents: samplePNG())
        wrapper.preferredFilename = "图.png"
        content.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
      }
      view.textStorage?.setAttributedString(content)
      view.setSelectedRange(NSRange(location: content.length, length: 0))
      window.makeFirstResponder(view)
      returns = 0
      strayUps = 0
      textAtReturn = nil
      returnedAt = nil
      isChat = false
      down = []
    case .chat: isChat = true
    case .activate:
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(view)
    case .yield:
      if let pid = command.pid, let other = NSRunningApplication(processIdentifier: pid) { NSApp.yieldActivation(to: other) }
    case .state: break
    }
    let range = view.selectedRange()
    let state = WindowState(text: view.string, selectionStart: range.location, selectionLength: range.length,
                            returns: returns, textAtReturn: textAtReturn, returnedAt: returnedAt, lineAtReturn: lineAtReturn, strayUps: strayUps, isKey: window.isKeyWindow, isComposing: view.hasMarkedText(), frame: window.frame)
    let reply = (try? JSONEncoder().encode(state)) ?? Data()
    FileHandle.standardOutput.write(reply + Data("\n".utf8))
  }
}

func samplePNG() -> Data {
  let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  for x in 0..<32 { for y in 0..<32 { image.setColor(NSColor(deviceRed: CGFloat(x) / 32, green: CGFloat(y) / 32, blue: 0.5, alpha: 1), atX: x, y: y) } }
  return image.representation(using: .png, properties: [:])!
}
