import SwiftUI
@preconcurrency import Translation
import YiTiaoCore

/// 触发系统自带的语言包下载，并盯着它装好。
struct DownloadView: View {
  enum Phase { case waiting, stopped, ready }

  let language: TargetLanguage
  /// 预览时为 nil，不触发真正的下载。
  let translator: AppleTranslator?
  let close: () -> Void
  @State var phase: Phase = .waiting
  @State private var request: TranslationSession.Configuration?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label {
        Text(title).font(.headline)
      } icon: {
        Image(systemName: phase == .ready ? "checkmark.circle.fill" : "arrow.down.circle")
          .foregroundStyle(phase == .ready ? Color.green : .accentColor)
      }
      Text(detail).fixedSize(horizontal: false, vertical: true)
      if phase != .ready {
        Text("没看到系统弹窗？打开“系统设置 → 通用 → 语言与地区 → 翻译语言”，下载简体中文和\(language.name)。下好后这里会自动更新。")
          .font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        switch phase {
        case .waiting: Button("打开系统设置") { SystemSettings.openLanguages() }
        case .stopped:
          Button("打开系统设置") { SystemSettings.openLanguages() }
          Button("重新下载", action: ask).keyboardShortcut(.defaultAction)
        case .ready: Button("好", action: close).keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(20)
    .frame(width: 400)
    .translationTask(request) { session in
      do { try await session.prepareTranslation() } catch {
        if phase == .waiting, !Task.isCancelled { phase = .stopped }
      }
    }
    .task {
      guard let translator else { return }
      ask()
      // 用户也可能改去系统设置里下载，所以不只看上面那一步的结果。
      while !Task.isCancelled {
        if await translator.status(for: language) == .installed { phase = .ready; return }
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private var title: String {
    switch phase {
    case .waiting: "下载\(language.name)语言包"
    case .stopped: "还没有下载"
    case .ready: "\(language.name)语言包可以用了"
    }
  }

  private var detail: String {
    switch phase {
    case .waiting: "系统会弹出下载确认，点“下载”就行。只需下载一次，之后断网也能翻译。"
    case .stopped: "下载被取消了，或者没有成功。检查网络后可以再试一次。"
    case .ready: "之后断网也能翻译。浮条还开着的话，点“好”会自动重新翻译。"
    }
  }

  private func ask() {
    guard let translator else { return }
    phase = .waiting
    if request == nil {
      request = .init(
        source: AppleTranslator.source, target: AppleTranslator.target(language),
        preferredStrategy: translator.strategy)
    } else {
      request?.invalidate()
    }
  }
}
