/// 用户在按键，译条听到了没有。
/// 监听坏掉或被系统挡住时不会有任何通知，看着还是开着的，只能拿系统的按键计数来对。
public struct Hearing {
  private var pressed: UInt32?
  private var heard: UInt32 = 0
  private var missed: UInt32 = 0
  private var misses = 0

  public init() {}

  /// 隔一会儿对一次。返回 true 表示用户按的键一个都没听到。
  /// 系统的计数比监听慢约 0.3 秒，刚听到的键可能下一次才算进去，所以对不上一次不算数。
  public mutating func isDeaf(pressed now: UInt32, heard nowHeard: UInt32) -> Bool {
    defer { pressed = now; heard = nowHeard }
    guard let pressed else { return false }
    guard nowHeard == heard else { missed = 0; misses = 0; return false }
    if now != pressed { missed &+= now &- pressed; misses += 1 }
    return misses >= 2 && missed >= 3
  }
}
