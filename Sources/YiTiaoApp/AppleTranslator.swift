import Foundation
// 框架按 Swift 5 模式编译，TranslationSession 没标 Sendable，这里降级检查。
@preconcurrency import Translation
import YiTiaoCore

/// 用系统自带的翻译，全程在本机完成。
final class AppleTranslator: Translator {
  typealias Strategy = TranslationSession.Strategy

  static let source = Locale.Language(identifier: "zh-Hans")

  /// 默认求快，边打边译对延迟更敏感。两种策略的速度和译文质量都待语言包下载后实测再定。
  var strategy: Strategy { didSet { if strategy != oldValue { current = nil } } }
  /// 由外面负责显示下载窗口。
  var onOfferDownload: ((TargetLanguage) -> Void)?

  private struct Current { let language: TargetLanguage; let session: TranslationSession }
  /// 复用同一个 session，省去每次重新加载模型的时间。
  private var current: Current?

  init(strategy: Strategy = .lowLatency) { self.strategy = strategy }

  func translate(_ text: String, to language: TargetLanguage) async throws -> String {
    let reused = current?.language == language
    do {
      return try await run(text, to: language)
    } catch let error as TranslatorError {
      // 放久了的 session 可能已失效，换新的再试一次。
      guard reused, error == .failed else { throw error }
      return try await run(text, to: language)
    }
  }

  func offerDownload(for language: TargetLanguage) { onOfferDownload?(language) }

  func status(for language: TargetLanguage) async -> LanguageAvailability.Status {
    await Self.status(for: language, strategy: strategy)
  }

  /// 每次新建查询对象，免得下载完还拿到旧状态。
  static func status(for language: TargetLanguage, strategy: Strategy) async -> LanguageAvailability.Status {
    await LanguageAvailability(preferredStrategy: strategy).status(from: source, to: target(language))
  }

  static func target(_ language: TargetLanguage) -> Locale.Language { .init(identifier: language.code) }

  private func run(_ text: String, to language: TargetLanguage) async throws -> String {
    let session = try await session(for: language)
    do {
      return try await withTaskCancellationHandler {
        try await session.translate(text).targetText
      } onCancel: {
        session.cancel()
      }
    } catch {
      // 出错或取消过的 session 不能再用。
      if current?.session === session { current = nil }
      if Task.isCancelled { throw CancellationError() }
      throw Self.simplify(error)
    }
  }

  private func session(for language: TargetLanguage) async throws -> TranslationSession {
    if let current, current.language == language { return current.session }
    let strategy = strategy
    let status = await Self.status(for: language, strategy: strategy)
    try Task.checkCancellation()
    switch status {
    case .installed: break
    case .supported: throw TranslatorError.languagePackMissing
    case .unsupported: throw TranslatorError.unsupported
    @unknown default: throw TranslatorError.failed
    }
    let session = TranslationSession(
      installedSource: Self.source, target: Self.target(language), preferredStrategy: strategy)
    if strategy == self.strategy { current = Current(language: language, session: session) }
    return session
  }

  private static func simplify(_ error: Error) -> TranslatorError {
    switch error {
    case TranslationError.notInstalled: .languagePackMissing
    case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
      TranslationError.unsupportedLanguagePairing: .unsupported
    default: .failed
    }
  }
}
