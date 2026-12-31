import Foundation
import Observation

/// 浮条的全部交互规则。界面只负责显示它的状态、把按键转给它。
@Observable
public final class BarSession {
  public enum Phase: Equatable, Sendable {
    case closed, editing, bringingIn, waitingToFill, filling
    /// 中途点了别处：不再自动填，只能复制。
    case detached
  }

  /// 右下角显示什么操作。
  public enum PrimaryAction: Equatable, Sendable { case close, fill, waiting, retry, copyByReturn, copyByClick, copyPending }

  public struct Timing: Sendable {
    /// 本机翻译一句约 50 毫秒，只需等输入法把一个词上完屏。
    public var debounce: Duration = .milliseconds(60)
    public var translationTimeout: Duration = .seconds(8)
    public var copiedNotice: Duration = .milliseconds(1500)
    /// 用回车复制时浮条还占着键盘，早点让出来，用户才能按 ⌘V。不能立刻让：连按的第二下回车会落进聊天框。
    public var copiedNoticeWithKeyboard: Duration = .milliseconds(700)
    public var undeliveredNotice: Duration = .seconds(8)
    /// 复制图标打上勾，隔这么久变回来。
    public var copiedMark: Duration = .milliseconds(1500)
    /// 按下发送后，等这么久聊天框才清空。
    public var sendSettle: Duration = .milliseconds(40)
    /// 按回车时译文还差一点，等这么短用户感觉不到，算看过。
    public var unnoticedWait: Duration = .milliseconds(300)
    /// 自动出来的浮条字删光后隔这么久收起。输入法上屏时会先清空再写入，不能当成删光。
    public var blankClose: Duration = .milliseconds(150)
    /// 判断不出是不是在打拼音时，最多藏这么久。不能让看不见的浮条一直占着键盘。
    public var probeLimit: Duration = .milliseconds(1000)
    /// 浮条刚拿到键盘时输入法还没接上来，字母会直接变成英文。隔这么久收回来重打，都不行才算在打英文。
    /// 实测一般 60 毫秒接上，程序刚启动时要 280 毫秒。
    public var probeRetries: [Duration] = [.milliseconds(60), .milliseconds(100), .milliseconds(160), .milliseconds(250)]
    /// 接上过之后都是头一次就成，只多试一次，免得打英文时等太久。
    public var laterProbeRetries: [Duration] = [.milliseconds(80)]
    public var draftLife: Duration = .seconds(600)
    public init() {}
  }

  struct Entry: Equatable { var original: String; var translation: String }

  public private(set) var phase: Phase = .closed
  /// 已经选定的文字，不含正在打的拼音。
  public private(set) var original = ""
  /// 每次由程序改写原文时加一，界面据此刷新文本框。
  public private(set) var originalRevision = 0
  public private(set) var isComposing = false
  public private(set) var hasKeyboard = false
  public private(set) var translation = ""
  /// 当前译文对应的原文。和 original 不一致就是旧译文。
  public private(set) var translationSource = ""
  public private(set) var translationFailed = false
  public private(set) var notice: Notice?
  /// 译文还没更新完就点了复制，等更新完再复制。
  public private(set) var copyWhenReady = false
  public private(set) var language: TargetLanguage
  /// 用户一打字就自动出来的，不是按快捷键叫出来的。
  public private(set) var openedAutomatically = false
  /// 自动打开后，先看这一下是不是在打拼音。看清之前字还可能要还回去。
  public private(set) var isProbing = false
  /// 还没看清，而且上次就是在打英文：先不露面。平时一打字就露面，等看清了再出来会让人觉得慢。
  public private(set) var isHidden = false
  /// 叫出浮条的那个字母。它要等输入法接上来才进得了文本框，先画出来，不让人看着空框。
  public private(set) var firstLetter = ""
  /// 刚复制过译文，复制图标打着勾。
  public private(set) var justCopied = false
  /// 这句译文用户已经拿走了，esc 只是关掉，不用再把原文放回去。
  public private(set) var isTaken = false
  /// 刚才的字母没经过输入法，隔这么久重打一遍。打之前要调 retryProbe()。
  @ObservationIgnored public var onProbeRetry: ((Duration) -> Void)?
  /// 用户在打英文：字没进浮条，要原样还给原来的软件。
  @ObservationIgnored public var onTypesEnglish: (() -> Void)?
  /// 用户多半以为自己在打中文，输入法却停在英文。不说一声，看着就像浮条没出来。
  @ObservationIgnored public var onUnexpectedEnglish: ((Target?) -> Void)?
  /// 译文刚填进输入框、还没发出去。
  @ObservationIgnored public var onFilled: (() -> Void)?
  /// 填好了但没替用户发送。第二个参数是填进了哪里。
  @ObservationIgnored public var onNotSent: ((NotSent, Target) -> Void)?
  public let rules: AppRules
  public let autoOpen: AutoOpenGate

  @ObservationIgnored public weak var presenter: BarPresenter?

  @ObservationIgnored private let bridge: FieldBridge
  @ObservationIgnored private let translator: Translator
  @ObservationIgnored private let timing: Timing
  @ObservationIgnored public private(set) var target: Target?
  @ObservationIgnored private var replacingAll = false
  /// 原来的输入框里有图片之类，填入会弄丢或弄乱内容。
  @ObservationIgnored private var copyOnly = false
  @ObservationIgnored private var last: Entry?
  /// 没写完就点了别处。短时间内回到同一个软件接着写。
  @ObservationIgnored private var draft: (text: String, app: String?, savedAt: ContinuousClock.Instant)?
  @ObservationIgnored private var erasing = 0
  @ObservationIgnored private var followsFill = false
  @ObservationIgnored private var waitingSince: ContinuousClock.Instant?
  @ObservationIgnored private var blankTask: Task<Void, Never>?
  @ObservationIgnored private var probeTask: Task<Void, Never>?
  @ObservationIgnored private var retries = 0
  @ObservationIgnored private var isRetrying = false
  @ObservationIgnored private var hasComposed = false
  @ObservationIgnored private var staysAfterCopy = false
  @ObservationIgnored private var copiedTask: Task<Void, Never>?
  @ObservationIgnored private var debounceTask: Task<Void, Never>?
  @ObservationIgnored private var translateTask: Task<Void, Never>?
  @ObservationIgnored private var waitTask: Task<Void, Never>?
  @ObservationIgnored private var closeTask: Task<Void, Never>?
  /// 打开、关闭时加一，让上一次浮条遗留的异步结果作废。
  @ObservationIgnored private var generation = 0
  /// 每次启动翻译加一。超时后放弃的那次即使晚到，也不能动新一次的状态。
  @ObservationIgnored private var run = 0

  public init(bridge: FieldBridge, translator: Translator, rules: AppRules = AppRules(), timing: Timing = .init()) {
    self.bridge = bridge; self.translator = translator; self.rules = rules; self.timing = timing
    autoOpen = AutoOpenGate(rules: rules)
    language = rules.defaultLanguage
    bridge.onSend = { [weak self] in self?.sendPressed() }
  }

  /// 替用户按了回车。等聊天框清空，浮条就跟着消失；后面确认有没有发出去，不用让他等着看。
  private func sendPressed() {
    let turn = generation
    Task { [timing] in
      try? await Task.sleep(for: timing.sendSettle)
      if turn == generation, phase == .filling { presenter?.hide() }
    }
  }

  /// 有人盯着目标输入框时，才能靠记忆知道它是空的。
  public func watchField(_ on: Bool) { bridge.watchField(on) }
  public func fieldTouched() { bridge.fieldTouched() }

  public var isFresh: Bool { !original.isEmpty && translationSource == original && !translation.isEmpty }
  public var canRestoreLast: Bool { last != nil && original.isEmpty && !isComposing }

  /// 现在按回车会不会发送，界面据此写按键提示。
  public var returnSends: Bool {
    rules.rule(for: target?.bundleID)?.sends == true && bridge.canFill
  }

  public var primaryAction: PrimaryAction {
    switch phase {
    case .waitingToFill: return .waiting
    case .detached where copyWhenReady: return .copyPending
    case .detached: return hasKeyboard ? .copyByReturn : .copyByClick
    default:
      if isBlank { return .close }
      return translationFailed ? .retry : .fill
    }
  }

  private var isBlank: Bool { original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  // MARK: 快捷键

  public func hotkeyPressed() {
    switch phase {
    case .closed: open()
    case .editing where original.isEmpty && !isComposing: Task { await bringIn() }
    case .editing: presenter?.show(near: target)
    case .detached: reattach()
    case .bringingIn, .waitingToFill, .filling: break
    }
  }

  /// 用户在指定的软件里开始打字。
  /// digits 是紧挨在前面、已经落进输入框的数字，比如“3点”的 3：一起翻译，填入时把框里的删掉。
  /// followsFill 表示紧接着上一句译文，两句之间要空一格。
  /// letter 是刚按下的那个字母，caret 是打开之前问到的光标位置。
  public func openAutomatically(after digits: String = "", followsFill: Bool = false, letter: String = "", caret: CaretAnswer? = nil) {
    guard phase == .closed else { return }
    open(automatically: true, after: digits, letter: letter, caret: caret)
    self.followsFill = followsFill
    probeTask = Task { [timing] in
      try? await Task.sleep(for: timing.probeLimit)
      if !Task.isCancelled { stopProbing(); isRetrying = false }
    }
  }

  private func stopProbing() {
    isProbing = false; isHidden = false; firstLetter = ""
  }

  private func open(automatically: Bool = false, after digits: String = "", letter: String = "", caret: CaretAnswer? = nil) {
    let draft = draft
    reset()
    // 看清是不是在打拼音之前先留着，打的是英文就还回去。
    self.draft = automatically ? draft : nil
    openedAutomatically = automatically
    isProbing = automatically
    isHidden = automatically && autoOpen.expectsEnglish
    target = caret.map { bridge.frontmostTarget(caret: $0) } ?? bridge.frontmostTarget()
    language = rules.language(for: target?.bundleID)
    phase = .editing
    let kept = draft.flatMap { $0.app == target?.bundleID && $0.savedAt.duration(to: .now) < timing.draftLife ? $0.text : nil } ?? ""
    erasing = digits.count
    if !(kept + digits).isEmpty { setOriginal(kept + digits) } else if automatically { firstLetter = letter }
    presenter?.show(near: target)
  }

  /// 用户换了聊天，刚才没写完的不能带到这里来。按 ↑ 仍能找回。
  public func forgetDraft() { draft = nil }

  /// 点过别处后又按快捷键，是明确要在当前位置继续。带入的内容不能续：替换对象可能已经变了。
  private func reattach() {
    keepOpen()
    guard !replacingAll, !copyOnly else { presenter?.show(near: target); return }
    target = bridge.frontmostTarget() ?? target
    useLanguage(rules.language(for: target?.bundleID))
    phase = .editing
    notice = nil
    presenter?.show(near: target)
  }

  func bringIn() async {
    guard phase == .editing, let target else { return }
    let turn = generation
    phase = .bringingIn
    presenter?.hide()
    let result = await bridge.bringIn(from: target)
    guard turn == generation else { return }
    phase = .editing
    switch result {
    case .text(let text):
      let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if clean.isEmpty { notice = Self.nothingFound; break }
      replacingAll = true
      setOriginal(clean == last?.translation ? last!.original : clean)
    case .hasAttachments(let text):
      if let text, !text.isEmpty { setOriginal(text) }
      phase = .detached
      copyOnly = true
      notice = Notice("输入框里有图片或文件，不会替换，只能复制译文")
      // 要等取消全选做完再显示浮条。否则键盘先被抢回来，用户回去一打字就会盖掉图片和文字。
      await bridge.collapseSelection(in: target)
      guard turn == generation else { return }
    case .nothing: notice = Self.nothingFound
    case .empty: notice = Notice("输入框是空的，直接在这里打")
    case .unrecognized: notice = Notice("没认出打好的字。光标放到最后再试，或直接在这里打")
    case .needsPermission: notice = Self.permission("要先在系统设置里允许译条，才能带入文字")
    case .clipboardDenied: notice = Notice("系统设置里不允许译条读剪贴板，没法带入。可以直接在这里打字")
    // 用户已经去了别的软件，再显示浮条会抢走他正在用的键盘。
    case .targetChanged: finish(); return
    }
    presenter?.show(near: target)
  }

  // MARK: 打字与翻译

  /// 在浮条里按 ⇧，输入法自己也切换了。回到原来的软件，它还是这个状态。
  public func inputMethodToggled() { autoOpen.toggledMode(in: autoOpen.currentApp) }

  public func textChanged(_ text: String, composing: Bool) {
    guard phase == .editing || phase == .waitingToFill || phase == .detached else { return }
    if isProbing {
      // 等着重打，现在框里的都不算。
      if isRetrying { return }
      let typed = text.hasPrefix(original) ? text.dropFirst(original.count) : text[...]
      if typed.isEmpty, !composing { return }
      // 没经过拼音就直接上屏的字母：输入法还没接上来，或者在英文状态。
      if !typed.isEmpty, typed.unicodeScalars.allSatisfy(\.isASCII) {
        if retryLater() { return }
        if !autoOpen.misjudged { handBack(); return }
      } else {
        hasComposed = true
        autoOpen.provedChinese()
      }
      stopProbing()
      draft = nil
    }
    closeIfBlank(text, composing: composing)
    if composing || text != original { keepOpen() }
    if composing != isComposing { isComposing = composing }
    if phase == .waitingToFill, composing || text != original { cancelWaiting() }
    guard text != original else { return }
    original = text
    textDidChange(immediately: false)
  }

  private func retryLater() -> Bool {
    let waits = hasComposed && !autoOpen.misjudged ? timing.laterProbeRetries : timing.probeRetries
    guard let onProbeRetry, retries < waits.count else { return false }
    isRetrying = true
    retries += 1
    onProbeRetry(waits[retries - 1])
    return true
  }

  /// 清掉刚才没经过输入法的字母，准备重打。
  public func retryProbe() {
    guard isRetrying else { return }
    isRetrying = false
    isComposing = false
    originalRevision += 1
    presenter?.show(near: target)
  }

  private func handBack() {
    let draft = draft, target = target, isExpected = autoOpen.expectsEnglish
    finish()
    presenter?.hide()
    self.draft = draft
    onTypesEnglish?()
    if !isExpected { onUnexpectedEnglish?(target) }
  }

  /// 和输入法一样：字删光了就收起，不占着键盘。按快捷键打开的留着，用户就是要用它。
  private func closeIfBlank(_ text: String, composing: Bool) {
    blankTask?.cancel()
    guard openedAutomatically, phase == .editing, !composing, text.isEmpty else { return }
    blankTask = Task { [timing] in
      try? await Task.sleep(for: timing.blankClose)
      guard !Task.isCancelled, phase == .editing, original.isEmpty, !isComposing else { return }
      finish()
      presenter?.hide()
    }
  }

  /// 用户还在用，撤掉“稍后自动关闭”和“翻完就复制”。
  private func keepOpen() {
    closeTask?.cancel()
    copyWhenReady = false
  }

  private func setOriginal(_ text: String) {
    original = text
    isComposing = false
    originalRevision += 1
    textDidChange(immediately: true)
  }

  private func textDidChange(immediately: Bool) {
    notice = nil
    translationFailed = false
    justCopied = false; isTaken = false
    debounceTask?.cancel()
    guard !isBlank else { translation = ""; translationSource = ""; return }
    guard translationSource != original else { return }
    if immediately { startTranslating(); return }
    debounceTask = Task { [timing] in
      try? await Task.sleep(for: timing.debounce)
      if !Task.isCancelled { startTranslating() }
    }
  }

  /// 同一时间只跑一次翻译；跑完发现原文又变了，就接着翻最新的。
  private func startTranslating() {
    debounceTask?.cancel()
    guard translateTask == nil, !isBlank, translationSource != original else { return }
    run += 1
    let turn = run
    translateTask = Task {
      while turn == run, !isBlank, translationSource != original, !translationFailed {
        let source = original, wanted = language
        do {
          let result = Self.needsTranslation(source) ? try await translator.translate(source, to: wanted) : source
          guard turn == run else { return }
          if wanted != language || isBlank { continue }
          if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw TranslatorError.failed }
          translation = result
          translationSource = source
        } catch {
          guard turn == run else { return }
          if source != original || wanted != language { continue }
          fail(error)
        }
      }
      guard turn == run else { return }
      translateTask = nil
      if phase == .waitingToFill, isFresh { await fill() }
      else if copyWhenReady, isFresh { if staysAfterCopy { copyTranslation() } else { copyAndClose() } }
    }
  }

  private func fail(_ error: Error) {
    translationFailed = true
    copyWhenReady = false
    waitTask?.cancel()
    if phase == .waitingToFill { phase = .editing }
    switch error as? TranslatorError {
    case .languagePackMissing:
      notice = Notice("还没下载\(language.name)语言包", isError: true, action: .downloadLanguage, actionTitle: "下载")
    case .unsupported: notice = Notice("系统翻译不支持译成\(language.name)", isError: true)
    default: notice = Notice("没翻出来，原文还在", isError: true)
    }
  }

  /// 没有汉字就不用翻，原样填入。
  static func needsTranslation(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.properties.isIdeographic }
  }

  public func setLanguage(_ new: TargetLanguage) {
    guard new != language else { return }
    // 在哪个软件里改的，就记在哪个软件上。
    rules.setLanguage(new, for: target?.bundleID)
    useLanguage(new)
  }

  private func useLanguage(_ new: TargetLanguage) {
    guard new != language else { return }
    language = new
    translation = ""; translationSource = ""
    guard phase != .closed else { return }
    keepOpen()
    textDidChange(immediately: true)
  }

  // MARK: 按键

  public func returnPressed() {
    guard !isComposing, !isBlank else { return }
    switch phase {
    case .editing:
      if translationFailed { retry() }
      else if isFresh { Task { await fill() } }
      else { waitThenFill() }
    case .detached: copyAndClose()
    case .closed, .bringingIn, .waitingToFill, .filling: break
    }
  }

  private func retry() {
    translationFailed = false
    notice = nil
    startTranslating()
  }

  private func waitThenFill() {
    phase = .waitingToFill
    waitingSince = .now
    startTranslating()
    let turn = generation
    waitTask = Task { [timing] in
      try? await Task.sleep(for: timing.translationTimeout)
      guard !Task.isCancelled, turn == generation, phase == .waitingToFill else { return }
      translateTask?.cancel()
      translateTask = nil
      run += 1
      fail(TranslatorError.failed)
    }
  }

  private func cancelWaiting() {
    waitTask?.cancel()
    if phase == .waitingToFill { phase = .editing }
  }

  func fill() async {
    guard phase == .editing || phase == .waitingToFill, isFresh else { return }
    let reviewed = phase == .editing || waitingSince.map { $0.duration(to: .now) < timing.unnoticedWait } == true
    await deliver(followsFill && language.spacesSentences ? " " + translation : translation, reviewed: reviewed)
  }

  /// untranslated 为 true 时填的是原文：用户说这句不译。
  private func deliver(_ text: String, untranslated: Bool = false, reviewed: Bool = true) async {
    waitTask?.cancel()
    let entry = Entry(original: original, translation: isFresh ? translation : ""), what = untranslated ? "原文" : "译文"
    guard let target else {
      bridge.copy(text)
      last = entry
      phase = .detached
      notice = Notice("没找到要填入的窗口，\(what)已复制")
      closeLater(after: timing.undeliveredNotice)
      return
    }
    let turn = generation
    phase = .filling
    last = entry
    guard bridge.canFill else {
      bridge.copy(text)
      notice = Self.copiedNeedsPermission
      // 没权限就拦不了回车。先占着键盘等一会儿，连按的第二下才不会落进聊天框把草稿发出去。
      try? await Task.sleep(for: timing.copiedNoticeWithKeyboard)
      guard turn == generation else { return }
      presenter?.hide()
      leaveForManualPaste()
      return
    }
    let sending = returnSends && !untranslated
    presenter?.stepAside(coveringInput: sending && bridge.checksBySelecting(in: target, replacingAll: replacingAll, erasing: erasing))
    let result = await bridge.fill(text, into: target, replacingAll: replacingAll, erasing: erasing, sending: sending, reviewed: reviewed)
    erasing = 0
    guard turn == generation else { return }
    presenter?.hide()
    switch result {
    case .sent: finish(); return
    case .filled:
      finish()
      if !untranslated { onFilled?() }
      return
    case .filledNotSent(let why):
      // 字已经填好了，浮条没事可做。留着只会挡住输入框，还耽误接着打下一句。
      finish()
      onFilled?()
      onNotSent?(why, target)
      return
    default: break
    }
    bridge.copy(text.trimmingCharacters(in: .whitespaces))
    if result == .notConsumed {
      phase = .editing
      notice = Notice("可能没填进去。看一眼输入框，没有再按 ↩。\(what)已复制", isError: true)
      presenter?.show(near: target)
      return
    }
    notice = result == .needsPermission
      ? Self.copiedNeedsPermission : Notice("窗口变了，没有填入。\(what)已复制，可按 ⌘V 粘贴")
    leaveForManualPaste()
  }

  /// 接下来要用户自己粘贴，所以键盘留在原来的软件里。
  private func leaveForManualPaste() {
    phase = .detached
    presenter?.show(near: target, takingKeyboard: false)
    closeLater(after: timing.undeliveredNotice)
  }

  public func escapePressed() {
    if phase == .waitingToFill { cancelWaiting(); return }
    // 自动出来的浮条按 esc，意思是“这句不译”。已经打的字原样还给输入框，不能让用户重打。
    // 译文已经复制走了，就只是关掉。
    if openedAutomatically, phase == .editing, target != nil, !isBlank, !replacingAll, !isTaken {
      Task { await deliver(original, untranslated: true) }
      return
    }
    close()
  }

  /// 用户说在这个软件里先不译了：已经打的字还给输入框，收起。
  public func putBack() {
    if phase == .waitingToFill { cancelWaiting() }
    escapePressed()
  }

  /// 关闭浮条。原文和译文留在内存里，下次按 ↑ 找回。
  public func close() {
    guard phase == .editing || phase == .detached || phase == .waitingToFill else { return }
    if !isBlank { last = Entry(original: original, translation: isFresh ? translation : "") }
    let selected = replacingAll && phase != .detached ? target : nil
    finish()
    presenter?.hide()
    if let selected { Task { await bridge.collapseSelection(in: selected) } }
  }

  /// 返回 true 表示已处理。
  public func upPressed() -> Bool {
    guard phase == .editing, canRestoreLast, let last else { return false }
    setOriginal(last.original)
    return true
  }

  /// ⌘C 或点复制图标：只复制，浮条留着接着用。
  public func copyTranslation() {
    guard phase == .detached || phase == .editing, !isBlank else { return }
    guard isFresh else {
      copyWhenReady = true; staysAfterCopy = true
      if translationFailed { retry() } else { startTranslating() }
      return
    }
    copyWhenReady = false
    last = Entry(original: original, translation: translation)
    isTaken = true
    copyPart(translation)
  }

  /// 用户用鼠标选中的那一段译文。
  public func copyPart(_ text: String) {
    guard !text.isEmpty else { return }
    bridge.copy(text)
    justCopied = true
    copiedTask?.cancel()
    copiedTask = Task { [timing] in
      try? await Task.sleep(for: timing.copiedMark)
      if !Task.isCancelled { justCopied = false }
    }
  }

  public func copyAndClose() {
    guard phase == .detached || phase == .editing, !isBlank else { return }
    guard isFresh else {
      copyWhenReady = true; staysAfterCopy = false
      if translationFailed { retry() } else { startTranslating() }
      return
    }
    copyWhenReady = false
    bridge.copy(translation)
    last = Entry(original: original, translation: translation)
    notice = Notice(replacingAll ? "已复制，先全选再粘贴" : "已复制，按 ⌘V 粘贴")
    closeLater(after: hasKeyboard ? timing.copiedNoticeWithKeyboard : timing.copiedNotice)
  }

  private func closeLater(after delay: Duration) {
    closeTask?.cancel()
    let turn = generation
    closeTask = Task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, turn == generation else { return }
      finish()
      presenter?.hide()
    }
  }

  /// 语言包装好后调用。下载窗口占用过键盘，这里把浮条接回来并重新翻译。
  /// 带入的内容仍只能复制：期间用户可能换过聊天。
  public func languageReady() {
    guard phase == .editing || phase == .detached, translationFailed else { return }
    if phase == .detached, !replacingAll, !copyOnly { phase = .editing }
    retry()
    presenter?.show(near: target)
  }

  public func performNoticeAction() {
    switch notice?.action {
    case .openPermissionSettings: bridge.openPermissionSettings()
    case .downloadLanguage: translator.offerDownload(for: language)
    case nil: break
    }
  }

  // MARK: 键盘焦点

  public func keyboardGained() {
    guard phase != .closed else { return }
    hasKeyboard = true
    // 用户又点回浮条，说明还要用，别自动关。
    closeTask?.cancel()
  }

  /// 和输入法一样，键盘一走就收起。自己隐藏浮条时 phase 已经不是 editing，不会走到这里。
  public func keyboardLost() {
    hasKeyboard = false
    guard phase == .editing || phase == .waitingToFill else { return }
    cancelWaiting()
    // 正按提示去下载语言包或开权限，浮条留着等他回来。
    if notice?.action != nil, !isBlank { phase = .detached; return }
    let text = original, app = target?.bundleID
    if !isBlank { last = Entry(original: text, translation: isFresh ? translation : "") }
    // 带入的内容不能接着写：替换对象可能已经变了。译文已经复制走的，这句就算写完了。
    let keeps = !isBlank && !replacingAll && !isTaken
    finish()
    presenter?.hide()
    if keeps { draft = (text, app, .now) }
  }

  // MARK: 收尾

  private func finish() { reset(); phase = .closed }

  private func reset() {
    generation += 1
    run += 1
    copyWhenReady = false
    debounceTask?.cancel(); translateTask?.cancel(); waitTask?.cancel(); closeTask?.cancel()
    blankTask?.cancel(); probeTask?.cancel(); copiedTask?.cancel()
    debounceTask = nil; translateTask = nil; waitTask = nil; closeTask = nil
    original = ""; originalRevision += 1; isComposing = false; hasKeyboard = false
    translation = ""; translationSource = ""; translationFailed = false
    notice = nil; target = nil; replacingAll = false; copyOnly = false; openedAutomatically = false
    stopProbing(); isRetrying = false; retries = 0; erasing = 0; followsFill = false; draft = nil
    justCopied = false; isTaken = false; staysAfterCopy = false
  }

  private static let nothingFound = Notice("没取到文字。先点一下输入框再试")
  private static let copiedNeedsPermission = permission("译文已复制，按 ⌘V 粘贴。在系统设置里允许译条后可自动填入")
  private static func permission(_ text: String) -> Notice {
    Notice(text, action: .openPermissionSettings, actionTitle: "去打开")
  }
}
