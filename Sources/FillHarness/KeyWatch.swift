import AppKit

/// 记下测试期间每个键送给了哪个程序，不看是什么键。系统弹“正在验证…”之类的小窗时会把键盘拿走，
/// 那时的失败和译条无关，要能分得出来。
final class KeyWatch {
  private var stolen: [String: Int] = [:]
  private var tap: CFMachPort?

  init() {
    tap = CGEvent.tapCreate(
      tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
      eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
      callback: { _, _, event, info in
        let pid = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        if let info { MainActor.assumeIsolated { Unmanaged<KeyWatch>.fromOpaque(info).takeUnretainedValue().sent(to: pid) } }
        return Unmanaged.passUnretained(event)
      },
      userInfo: Unmanaged.passUnretained(self).toOpaque())
    guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
  }

  private func sent(to pid: pid_t) {
    guard pid > 0 else { return }
    let app = NSRunningApplication(processIdentifier: pid)
    // 测试窗口是本程序自己拉起的子进程，用的是同一个可执行文件。
    if pid == getpid() || app?.executableURL?.lastPathComponent == Bundle.main.executableURL?.lastPathComponent { return }
    stolen[app?.localizedName ?? app?.executableURL?.lastPathComponent ?? "进程 \(pid)", default: 0] += 1
  }

  /// 停止监听。有键被拿走时返回说明。
  func stop() -> String? {
    if let tap { CFMachPortInvalidate(tap) }
    tap = nil
    guard !stolen.isEmpty else { return nil }
    return "有键被别的程序拿走，这次的失败不算数：" + stolen.map { "\($0.key) \($0.value) 个" }.joined(separator: "，")
  }
}
