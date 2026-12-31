import AppKit
import KeyboardShortcuts
import YiTiaoCore

/// 菜单栏图标和它的菜单。
final class StatusMenu: NSObject, NSMenuDelegate {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let languages = NSMenuItem(title: "译成", action: nil, keyEquivalent: "")
  private var permission: NSMenuItem?, blocked: NSMenuItem?, update: NSMenuItem?, app: NSMenuItem?, autoOpen: NSMenuItem?, sends: NSMenuItem?
  private let session: BarSession
  private let openBar: () -> Void
  private let toggleAutoOpen: () -> Void
  private let openSettings: () -> Void
  private let askPermission: () -> Void
  private let checkForUpdates: (() -> Void)?

  /// 没权限时打字毫无反应，用户会以为软件坏了。图标上点个点，菜单第一行直接说怎么办。
  var needsPermission = false { didSet { showWhatNeedsAttention() } }
  /// 有软件开着“安全键盘输入”，系统不让译条看到按键。
  var isBlocked = false { didSet { showWhatNeedsAttention() } }
  /// 有新版也用同一个点，不弹窗打断打字。
  var newVersion: String? { didSet { showWhatNeedsAttention() } }

  private func showWhatNeedsAttention() {
    let message = needsPermission ? "译条还不能用：要先在系统设置里允许"
      : isBlocked ? "浮条暂时不会自己出来：有软件开着“安全键盘输入”" : newVersion.map { "译条有新版 \($0)" }
    item.button?.image = message == nil ? Self.icon : Self.alertIcon
    item.button?.toolTip = message ?? "译条"
    item.button?.setAccessibilityLabel(message ?? "译条")
    permission?.isHidden = !needsPermission
    blocked?.isHidden = !isBlocked
    update?.title = newVersion.map { "更新到 \($0)…" } ?? "检查更新…"
  }

  init(
    session: BarSession, openBar: @escaping () -> Void, toggleAutoOpen: @escaping () -> Void,
    openSettings: @escaping () -> Void, askPermission: @escaping () -> Void,
    checkForUpdates: (() -> Void)?
  ) {
    self.session = session; self.openBar = openBar; self.toggleAutoOpen = toggleAutoOpen
    self.openSettings = openSettings; self.askPermission = askPermission
    self.checkForUpdates = checkForUpdates
    super.init()
    item.button?.image = Self.icon
    item.button?.setAccessibilityLabel("译条")
    item.button?.toolTip = "译条"
    item.menu = makeMenu()
  }

  /// 和程序 logo 用同一个“译”字，用户才认得出来。
  static let icon = draw(dotted: false)
  static let alertIcon = draw(dotted: true)

  private static func draw(dotted: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      let frame = NSBezierPath(roundedRect: rect.insetBy(dx: 1.25, dy: 1.25), xRadius: 4, yRadius: 4)
      frame.lineWidth = 1.5
      NSColor.black.setStroke()
      frame.stroke()
      let text = NSAttributedString(string: "译", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.black])
      // 按笔画的实际范围居中，按行高居中会偏。
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      let line = CTLineCreateWithAttributedString(text), ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      context.textPosition = CGPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY)
      CTLineDraw(line, context)
      if dotted {
        // 点的周围留一圈空，才不会和边框糊在一起。
        let dot = CGRect(x: rect.maxX - 7, y: rect.maxY - 7, width: 7, height: 7)
        context.setBlendMode(.clear)
        context.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
        context.setBlendMode(.normal)
        context.fillEllipse(in: dot)
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  private func makeMenu() -> NSMenu {
    let menu = NSMenu()
    menu.delegate = self
    permission = add("还不能用：点这里，在系统设置里允许译条…", #selector(permissionChosen), to: menu)
    permission?.isHidden = true
    // 只是说明，点不了：译条不知道是哪个软件，也不能替用户关。
    blocked = menu.addItem(withTitle: "浮条暂时不会自己出来：有软件开着“安全键盘输入”", action: nil, keyEquivalent: "")
    blocked?.isHidden = true
    let open = add("打开浮条", #selector(openBarChosen), to: menu)
    open.setShortcut(for: .openBar)
    menu.addItem(.separator())
    // 只管眼前这个软件，不用进设置就能改。
    app = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
    autoOpen = add("打字时自动打开", #selector(autoOpenChosen), to: menu)
    autoOpen?.setShortcut(for: .toggleAutoOpen)
    sends = add("按回车直接发送", #selector(sendsChosen), to: menu)
    menu.addItem(languages)
    languages.submenu = NSMenu()
    for (index, language) in TargetLanguage.all.enumerated() {
      add(language.name, #selector(languageChosen), to: languages.submenu!).tag = index
    }
    add("设置…", #selector(settingsChosen), to: menu, key: ",")
    menu.addItem(.separator())
    if checkForUpdates != nil { update = add("检查更新…", #selector(updateChosen), to: menu) }
    menu.addItem(withTitle: "退出译条", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    return menu
  }

  @discardableResult
  private func add(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "") -> NSMenuItem {
    let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
    item.target = self
    return item
  }

  func menuWillOpen(_ menu: NSMenu) {
    // 菜单开着时快捷键交给菜单项处理，否则可能触发两次，变成“带入”。
    KeyboardShortcuts.disable(.openBar, .toggleAutoOpen)
    let id = session.autoOpen.currentApp, rule = session.rules.rule(for: id), wanted = session.rules.language(for: id)
    app?.title = id.map { "在“\(AppInfo($0).name)”里" } ?? ""
    for entry in [app, autoOpen, sends] { entry?.isHidden = id == nil }
    autoOpen?.state = session.autoOpen.covers(id) ? .on : .off
    sends?.state = rule?.sends == true ? .on : .off
    languages.title = "译成\(wanted.name)"
    for (item, language) in zip(languages.submenu?.items ?? [], TargetLanguage.all) {
      item.state = language == wanted ? .on : .off
    }
  }

  func menuDidClose(_ menu: NSMenu) { KeyboardShortcuts.enable(.openBar, .toggleAutoOpen) }

  // 等菜单完全收起再动，键盘这时才回到用户原来的软件。
  @objc private func openBarChosen() { DispatchQueue.main.async { self.openBar() } }
  @objc private func autoOpenChosen() { toggleAutoOpen() }
  @objc private func permissionChosen() { askPermission() }
  @objc private func updateChosen() { checkForUpdates?() }
  @objc private func sendsChosen() {
    session.rules.update(session.autoOpen.currentApp) { $0.sends.toggle() }
  }
  @objc private func settingsChosen() { openSettings() }
  @objc private func languageChosen(_ sender: NSMenuItem) {
    session.rules.setLanguage(TargetLanguage.all[sender.tag], for: session.autoOpen.currentApp)
  }
}

/// 菜单栏程序不显示主菜单，但没有它，设置窗口就不能用 ⌘W 关。
/// 不放“编辑”菜单：浮条自己处理 ⌘C、⌘V，并且要在打拼音时忽略它们。
func makeMainMenu() -> NSMenu {
  let main = NSMenu()
  // 第一项固定是程序菜单。
  main.addItem(withTitle: "译条", action: nil, keyEquivalent: "").submenu = NSMenu()
  let window = NSMenu(title: "窗口")
  window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose), keyEquivalent: "w")
  main.addItem(withTitle: "窗口", action: nil, keyEquivalent: "").submenu = window
  return main
}
