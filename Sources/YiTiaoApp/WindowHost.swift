import AppKit
import SwiftUI

/// 普通小窗口。关掉就销毁内容，里面的定时检查随之停下。
final class WindowHost: NSObject, NSWindowDelegate {
  private var window: NSWindow?

  func show(title: String, content: some View) {
    let window = self.window ?? makeWindow()
    window.title = title
    let controller = NSHostingController(rootView: content)
    window.contentViewController = controller
    // 内容要到下一轮才定大小，不先设好就会按零尺寸居中，窗口偏到一边。
    window.setContentSize(controller.view.fittingSize)
    window.center()
    bringToFront()
  }

  /// 已经开着就只提到最前。
  @discardableResult
  func bringToFront() -> Bool {
    guard let window else { return false }
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    return true
  }

  func close() { window?.close() }

  func windowWillClose(_ notification: Notification) {
    window?.contentViewController = nil
    window = nil
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.collectionBehavior = [.moveToActiveSpace]
    window.delegate = self
    self.window = window
    return window
  }
}
