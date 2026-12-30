import AppKit
import ApplicationServices
import KeyboardShortcuts
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import YiTiaoCore

/// 软件的名字和图标。卸载了的只剩标识。
struct AppInfo: Identifiable {
  let id: String
  let name: String
  let icon: NSImage

  init(_ id: String) {
    self.id = id
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
    icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
  }
}

@Observable
final class SettingsModel {
  let session: BarSession
  let updates: Updates
  private(set) var readiness: Readiness
  /// 点过按钮才显示进一步的提示，平时不占地方。
  private(set) var clipboardWasEmpty = false
  private(set) var askedAccessibility = false
  private(set) var loginItemFailed = false
  /// 打开设置时还有没准备好的。
  let wasIncomplete: Bool

  @ObservationIgnored private let translator: AppleTranslator
  @ObservationIgnored private let openPermissionSettings: () -> Void
  /// 预览图用固定状态，不查系统。
  @ObservationIgnored private let isLive: Bool

  init(
    session: BarSession, translator: AppleTranslator, readiness: Readiness, updates: Updates, isLive: Bool = true,
    openPermissionSettings: @escaping () -> Void
  ) {
    self.session = session; self.translator = translator; self.readiness = readiness
    wasIncomplete = readiness.missingCount > 0
    self.updates = updates; self.isLive = isLive; self.openPermissionSettings = openPermissionSettings
  }

  var language: TargetLanguage { readiness.language }

  var autoOpens: Bool {
    get { session.autoOpen.isOn }
    set { session.autoOpen.isOn = newValue; if isLive { Preferences.autoOpen = newValue } }
  }

  /// 正开着、还没加进来的软件，多半就是用户想加的。
  var suggestedApps: [AppInfo] {
    let added = Set(session.rules.apps.map(\.id) + [Bundle.main.bundleIdentifier ?? ""])
    return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
      .compactMap(\.bundleIdentifier).filter { !added.contains($0) }.map(AppInfo.init)
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func chooseApp() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(filePath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.prompt = "添加"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if let id = Bundle(url: url)?.bundleIdentifier { session.rules.add(id) }
  }

  var opensAtLogin: Bool {
    get { readiness.loginItem == .enabled || readiness.loginItem == .requiresApproval }
    set {
      do {
        if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        loginItemFailed = false
      } catch { loginItemFailed = true }
      readiness.loginItem = SMAppService.mainApp.status
    }
  }

  /// 用户在系统设置里改完，这里要自己跟上。
  func keepRefreshing() async {
    guard isLive else { return }
    while !Task.isCancelled {
      let latest = await Readiness.current(languages: session.rules.languages, translator: translator)
      if latest != readiness { readiness = latest }
      try? await Task.sleep(for: .seconds(1))
    }
  }

  func fixAccessibility() {
    openPermissionSettings()
    askedAccessibility = true
  }

  func fixClipboard() {
    guard readiness.clipboard == .default else { SystemSettings.openPasteAccess(); return }
    // 系统只有在程序真的读过一次之后，才会询问并把它列进设置。读到的内容直接丢掉。
    Task {
      let wasEmpty = await Task.detached {
        let pasteboard = NSPasteboard.general
        guard let type = pasteboard.types?.first else { return true }
        _ = pasteboard.data(forType: type)
        return false
      }.value
      clipboardWasEmpty = wasEmpty
    }
  }

  func fixLanguagePack() { translator.offerDownload(for: language) }
}

struct SettingsView: View {
  @Bindable var model: SettingsModel
  @Bindable private var rules: AppRules
  @Bindable private var updates: Updates
  @State private var shortcut = KeyboardShortcuts.getShortcut(for: .openBar)

  /// 屏幕放得下就全部展开，放不下才滚动。
  private let maxHeight: CGFloat

  init(model: SettingsModel, maxHeight: CGFloat = (NSScreen.main?.visibleFrame.height ?? 800) - 40) {
    self.maxHeight = maxHeight; self.model = model; rules = model.session.rules; updates = model.updates
  }

  var body: some View {
    AtMost(height: maxHeight) { form }
      .task(id: model.session.rules.languages) { await model.keepRefreshing() }
  }

  private var form: some View {
    Form {
      Section { usage }
      // 没准备好就用不了，先办这几件。办完也留在原处，免得用户点到一半它自己跑了。
      if model.wasIncomplete { readinessSection }
      appsSection
      Section {
        LabeledContent("打开浮条") {
          recorder(.openBar) { shortcut = $0 }
        }
        if model.autoOpens {
          LabeledContent {
            recorder(.toggleAutoOpen)
          } label: {
            Text("开关自动打开")
            Text("只管眼前的软件。这会儿想直接打中文，按一下就不译。")
          }
        }
        Toggle("登录时自动启动", isOn: $model.opensAtLogin)
        if model.readiness.loginItem == .requiresApproval {
          fix("还差一步：在系统设置的“登录项”里允许译条。", "去允许") { SMAppService.openSystemSettingsLoginItems() }
        } else if model.loginItemFailed {
          Text("没设置成功。把译条放进“应用程序”文件夹，重新打开后再试。").font(.callout).foregroundStyle(.orange)
        }
      }
      if updates.isSupported {
        Section {
          Toggle(isOn: $updates.isAutomatic) {
            Text("自动检查更新")
            Text("每天去 GitHub 看一次有没有新版。译条只为这件事联网。")
          }
          LabeledContent(updates.available.map { "有新版 \($0)，现在是 \(Updates.version)" } ?? "当前版本 \(Updates.version)") {
            Button(updates.available == nil ? "检查更新" : "更新…") { updates.checkNow() }
          }
        }
      }
      if !model.wasIncomplete { readinessSection }
      Section {} footer: {
        Text("翻译在本机完成。你写的内容不会发到网上，也不会存到硬盘。")
          .font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .formStyle(.grouped)
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: 520)
  }

  private var readinessSection: some View {
    Section {
      if model.readiness.missingCount == 0 {
        ReadinessRow(
          title: "都准备好了", isReady: true,
          detail: "已经允许填入和使用剪贴板，\(model.language.name)语言包也下载好了，断网也能翻译。", button: nil, action: {})
      } else {
        accessibilityRow
        clipboardRow
        languagePackRow
      }
    } header: {
      if model.readiness.missingCount > 0 { Text("先做完这几步（还差 \(model.readiness.missingCount) 项）") }
    }
  }

  /// 每个软件一行，各设各的；最后一行管没列出来的。
  private var appsSection: some View {
    Section {
      Toggle(isOn: $model.autoOpens) {
        Text("开始打字时自动打开")
        Text("在勾选的软件里一打中文，浮条就出来。这句不想译就按 esc，字会放回输入框。")
      }
      Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
        GridRow {
          Text("软件").frame(maxWidth: .infinity, alignment: .leading)
          if model.autoOpens { Text("自动打开").gridColumnAlignment(.center) }
          Text("按回车")
          Text("译成")
          Text("")
        }
        .font(.callout).foregroundStyle(.secondary)
        ForEach($rules.apps) { $rule in
          let app = AppInfo(rule.id)
          GridRow {
            HStack(spacing: 8) {
              Image(nsImage: app.icon).resizable().frame(width: 20, height: 20)
              Text(app.name).lineLimit(1).truncationMode(.middle)
            }
            if model.autoOpens { Toggle("在\(app.name)里自动打开", isOn: $rule.autoOpens).toggleStyle(.checkbox).labelsHidden() }
            Picker("在\(app.name)里按回车", selection: $rule.sends) {
              Text("填入").tag(false)
              Text("直接发送").tag(true)
            }
            .labelsHidden().fixedSize()
            languagePicker("在\(app.name)里译成", $rule.language)
            Button("移除\(app.name)", systemImage: "minus.circle") { rules.remove(rule.id) }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("移除，改按“其他软件”处理")
          }
        }
        GridRow {
          Text("其他软件").foregroundStyle(.secondary)
          if model.autoOpens { Text("—").foregroundStyle(.tertiary).accessibilityLabel("不自动打开") }
          Text("填入").foregroundStyle(.secondary).padding(.leading, 8)
          languagePicker("在其他软件里译成", $rules.defaultLanguage)
          Text("")
        }
      }
      Menu("添加软件…") {
        ForEach(model.suggestedApps) { app in Button(app.name) { rules.add(app.id) } }
        Divider()
        Button("从“应用程序”里选…") { model.chooseApp() }
      }
      .fixedSize()
    } footer: {
      VStack(alignment: .leading, spacing: 4) {
        if model.autoOpens, !rules.apps.contains(where: \.autoOpens) {
          Text(rules.apps.isEmpty ? "还没选软件。点“添加软件…”，选你要在里面打外文的那个。" : "还没有勾选“自动打开”的软件。").foregroundStyle(.orange)
        } else if model.autoOpens, !model.readiness.accessibility {
          Text("要先允许上面的“填入译文”，自动打开才有效。").foregroundStyle(.orange)
        }
        if rules.apps.contains(where: \.sends) {
          Text("直接发送前会核对输入框：里面只有这句译文才发，有草稿或对不上就只填入。")
        }
      }
      .font(.callout).foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func recorder(_ name: KeyboardShortcuts.Name, onChange: @escaping (KeyboardShortcuts.Shortcut?) -> Void = { _ in }) -> some View {
    KeyboardShortcuts.Recorder(for: name, onChange: onChange)
      // 全局生效，设成 ⌘V 这类会让所有软件里的原功能失灵。
      .shortcutValidation {
        $0.modifiers == .command ? .disallow(reason: "只用 ⌘ 加一个键容易和其他软件冲突，请再加上 ⌃、⌥ 或 ⇧。") : .allow
      }
  }

  private func languagePicker(_ title: String, _ selection: Binding<TargetLanguage>) -> some View {
    Picker(title, selection: selection) { ForEach(TargetLanguage.all) { Text($0.name).tag($0) } }
      .labelsHidden().fixedSize()
  }

  private var usage: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(headline).font(.headline)
      Text("框里已经打好字时，连按两次快捷键可以整段翻译。")
        .foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var headline: String {
    guard let shortcut else { return "先在下面设一个快捷键，之后在任何输入框里按它就能用。" }
    let automatic = model.autoOpens ? rules.apps.filter(\.autoOpens).map { AppInfo($0.id).name } : []
    if !automatic.isEmpty {
      return "在\(automatic.joined(separator: "、"))里直接打中文，再按回车。别处先按 \(shortcut.description)。"
    }
    return "点一下要打字的输入框，按 \(shortcut.description)，打中文，再按回车填入译文。"
  }

  private var accessibilityRow: some View {
    ReadinessRow(
      title: "填入译文", isReady: model.readiness.accessibility,
      detail: model.readiness.accessibility
        ? "已允许"
        : model.askedAccessibility
          ? "列表里已经打开、这里却没变？把译条从列表里删掉，再点一次右边的按钮。"
          : "没有这项权限就只能复制。请在“\(SystemSettings.accessibilityName)”里打开译条。",
      button: "去打开", action: model.fixAccessibility)
  }

  private var clipboardRow: some View {
    let behavior = model.readiness.clipboard
    let detail =
      switch behavior {
      case .alwaysAllow: "已允许"
      case .alwaysDeny: "现在是拒绝，不能带入文字，填完也还原不了剪贴板。请改成“允许”。"
      case .ask: "系统会反复询问，打断填入。请把译条改成“允许”。"
      default:
        model.clipboardWasEmpty
          ? "剪贴板是空的，系统没有询问。先随便复制一段文字，再点一次。"
          : "填入时要借用一下剪贴板，用完还原。系统询问时请选允许。"
      }
    return ReadinessRow(
      title: "使用剪贴板", isReady: behavior == .alwaysAllow, detail: detail,
      button: behavior == .default ? "现在授权" : "去设置", action: model.fixClipboard)
  }

  private var languagePackRow: some View {
    let status = model.readiness.languagePack
    let detail =
      switch status {
      case .installed: "已下载，断网也能翻译"
      case .supported: "需要先下载一次，之后断网也能翻译。"
      case .unsupported: "系统不支持译成\(model.language.name)，请换一种语言。"
      default: "正在检查…"
      }
    return ReadinessRow(
      title: "\(model.language.name)语言包", isReady: status == .installed, detail: detail,
      button: status == .supported ? "下载" : nil, action: model.fixLanguagePack)
  }

  private func fix(_ text: String, _ button: String, action: @escaping () -> Void) -> some View {
    LabeledContent { Button(button, action: action) } label: {
      Text(text).font(.callout).foregroundStyle(.orange)
    }
  }
}

/// 按内容的高度来，但不超过上限。
private struct AtMost: Layout {
  let height: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideal = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
    return CGSize(width: ideal.width, height: min(ideal.height, height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews[0].place(at: bounds.origin, proposal: .init(bounds.size))
  }
}

private struct ReadinessRow: View {
  let title: String
  let isReady: Bool
  let detail: String
  let button: String?
  let action: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
        .foregroundStyle(isReady ? .green : .orange)
        .font(.title3)
        .accessibilityLabel(isReady ? "已就绪" : "未就绪")
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(detail).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      if !isReady, let button { Button(button, action: action) }
    }
  }
}
