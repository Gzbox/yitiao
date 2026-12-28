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
  private(set) var readiness: Readiness
  /// 点过按钮才显示进一步的提示，平时不占地方。
  private(set) var clipboardWasEmpty = false
  private(set) var askedAccessibility = false
  private(set) var loginItemFailed = false

  @ObservationIgnored private let translator: AppleTranslator
  @ObservationIgnored private let openPermissionSettings: () -> Void
  /// 预览图用固定状态，不查系统。
  @ObservationIgnored private let isLive: Bool

  init(
    session: BarSession, translator: AppleTranslator, readiness: Readiness, isLive: Bool = true,
    openPermissionSettings: @escaping () -> Void
  ) {
    self.session = session; self.translator = translator; self.readiness = readiness
    self.isLive = isLive; self.openPermissionSettings = openPermissionSettings
  }

  var language: TargetLanguage {
    get { session.language }
    set {
      session.setLanguage(newValue)
      if isLive { readiness.languagePack = nil }
    }
  }

  var autoOpens: Bool {
    get { session.autoOpen.isOn }
    set { session.autoOpen.isOn = newValue; if isLive { Preferences.autoOpen = newValue } }
  }

  var sendsByReturn: Bool {
    get { session.sendsByReturn }
    set { session.sendsByReturn = newValue; if isLive { Preferences.sendsByReturn = newValue } }
  }

  var autoOpenApps: [AppInfo] { session.autoOpen.apps.map(AppInfo.init) }

  func addApp(_ id: String?) {
    guard let id, !session.autoOpen.apps.contains(id) else { return }
    session.autoOpen.apps.append(id)
    if isLive { Preferences.autoOpenApps = session.autoOpen.apps }
  }

  func removeApp(_ id: String) {
    session.autoOpen.apps.removeAll { $0 == id }
    if isLive { Preferences.autoOpenApps = session.autoOpen.apps }
  }

  /// 正开着、还没加进来的软件，多半就是用户想加的。
  var suggestedApps: [AppInfo] {
    let added = Set(session.autoOpen.apps + [Bundle.main.bundleIdentifier ?? ""])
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
    addApp(Bundle(url: url)?.bundleIdentifier)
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
      let asked = language
      let latest = await Readiness.current(language: asked, translator: translator)
      if asked == language, latest != readiness { readiness = latest }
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
  @State private var shortcut = KeyboardShortcuts.getShortcut(for: .openBar)

  var body: some View {
    Form {
      Section { usage }
      autoOpenSection
      Section {
        LabeledContent("快捷键") {
          KeyboardShortcuts.Recorder(for: .openBar) { shortcut = $0 }
            // 全局生效，设成 ⌘V 这类会让所有软件里的原功能失灵。
            .shortcutValidation {
              $0.modifiers == .command ? .disallow(reason: "只用 ⌘ 加一个键容易和其他软件冲突，请再加上 ⌃、⌥ 或 ⇧。") : .allow
            }
        }
        Picker("译成", selection: $model.language) {
          ForEach(TargetLanguage.all) { Text($0.name).tag($0) }
        }
        Toggle(isOn: $model.sendsByReturn) {
          Text("按回车直接发送")
          Text("只在微信这类聊天软件里有效。发送前会核对输入框里只有这句译文，对不上就只填入。")
        }
        Toggle("登录时自动启动", isOn: $model.opensAtLogin)
        if model.readiness.loginItem == .requiresApproval {
          fix("还差一步：在系统设置的“登录项”里允许译条。", "去允许") { SMAppService.openSystemSettingsLoginItems() }
        } else if model.loginItemFailed {
          Text("没设置成功。把译条放进“应用程序”文件夹，重新打开后再试。").font(.callout).foregroundStyle(.orange)
        }
      }
      Section {
        accessibilityRow
        clipboardRow
        languagePackRow
      } header: {
        Text(model.readiness.missingCount == 0 ? "都准备好了" : "准备情况（还差 \(model.readiness.missingCount) 项）")
      } footer: {
        Text("翻译在本机完成。译条不联网，也不会把你写的内容存到硬盘。")
          .font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .formStyle(.grouped)
    .scrollDisabled(true)
    .fixedSize(horizontal: false, vertical: true)
    .frame(width: 500)
    .task(id: model.language) { await model.keepRefreshing() }
  }

  private var autoOpenSection: some View {
    Section {
      Toggle(isOn: $model.autoOpens) {
        Text("开始打字时自动打开")
        Text("在下面的软件里一打字，浮条就出来。这句不想译就按 esc，字会放回输入框，之后按快捷键恢复。")
      }
      if model.autoOpens {
        ForEach(model.autoOpenApps) { app in
          HStack {
            Image(nsImage: app.icon).resizable().frame(width: 20, height: 20)
            Text(app.name)
            Spacer()
            Button("移除", systemImage: "minus.circle") { model.removeApp(app.id) }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("移除\(app.name)")
          }
        }
        Menu("添加软件…") {
          ForEach(model.suggestedApps) { app in Button(app.name) { model.addApp(app.id) } }
          Divider()
          Button("从“应用程序”里选…") { model.chooseApp() }
        }
        .fixedSize()
        if !model.readiness.accessibility {
          Text("要先允许下面的“填入译文”，自动打开才有效。").font(.callout).foregroundStyle(.orange)
        }
      }
    }
  }

  private var usage: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(headline).font(.headline)
      Text((model.sendsByReturn ? "" : "只填入，不会替你发送。") + "框里已经打好字时，连按两次快捷键可以整段翻译。")
        .foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var headline: String {
    guard let shortcut else { return "先在下面设一个快捷键，之后在任何输入框里按它就能用。" }
    let verb = model.sendsByReturn ? "发送" : "填入"
    if model.autoOpens, !model.autoOpenApps.isEmpty {
      return "在\(model.autoOpenApps.map(\.name).joined(separator: "、"))里直接打中文，再按回车\(verb)译文。别处先按 \(shortcut.description)。"
    }
    return "点一下要打字的输入框，按 \(shortcut.description)，打中文，再按回车\(verb)译文。"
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
