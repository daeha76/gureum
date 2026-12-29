//
//  InputModeIndicator.swift
//  OSXCore
//
//  한영 전환 시 텍스트 커서 옆에 현재 입력 모드를 잠깐 보여준다.
//

import Cocoa
import InputMethodKit

/// 표시할 입력 모드의 종류.
enum InputModeKind: Equatable {
  case hangul
  case romanLowercase
  case romanUppercase

  init(inputMode: String, modifiers: NSEvent.ModifierFlags) {
    if RomanComposer.ComposerType(inputMode: inputMode) == nil {
      self = .hangul
    } else if modifiers.isDisjoint(with: [.shift, .capsLock]) {
      self = .romanLowercase
    } else {
      self = .romanUppercase
    }
  }
}

/// 배지의 모양. 모드별 생김새는 여기에서만 정한다.
struct InputModeBadgeStyle {
  let label: String
  let font: NSFont
  let size: NSSize
  let background: NSColor

  init(_ kind: InputModeKind) {
    switch kind {
    case .hangul:
      label = "한"
      font = .systemFont(ofSize: 13, weight: .semibold)
      size = NSSize(width: 26, height: 22)
      background = Self.accent
    case .romanLowercase:
      label = "a"
      font = .systemFont(ofSize: 13, weight: .medium)
      size = NSSize(width: 22, height: 20)
      background = .darkGray
    case .romanUppercase:
      // 소문자보다 크고 굵게 하여 대문자임이 바로 느껴지게 한다.
      label = "A"
      font = .systemFont(ofSize: 19, weight: .heavy)
      size = NSSize(width: 30, height: 28)
      background = Self.accent
    }
  }

  private static var accent: NSColor {
    if #available(macOS 10.14, *) {
      return .controlAccentColor
    } else {
      return .alternateSelectedControlColor
    }
  }
}

/// 입력 모드 표시기. 다른 모양의 표시기로 바꾸려면 이 프로토콜을 구현한다.
protocol InputModeIndicator: AnyObject {
  /// - Parameter held: 참이면 `hide()`나 다음 `show`까지 계속 표시한다. 거짓이면 잠시 뒤 사라진다.
  func show(_ kind: InputModeKind, held: Bool, client: IMKTextInput)
  func hide()
}

/// 텍스트 커서 옆에 작은 배지를 띄우는 표시기.
final class CaretInputModeIndicator: InputModeIndicator {
  private static let duration: TimeInterval = 0.8
  private static let fadeDuration: TimeInterval = 0.15
  /// 앱이 글자를 반영한 뒤의 커서 위치를 얻기 위한 지연 시간
  private static let caretDelay: TimeInterval = 0.03

  private lazy var badge = InputModeBadgeView(frame: .zero)
  private lazy var panel: NSPanel = makePanel()
  /// 새로 표시하거나 숨길 때마다 바뀌어, 이전에 예약된 작업을 무효로 만든다.
  private var generation = 0

  func show(_ kind: InputModeKind, held: Bool, client: IMKTextInput) {
    generation += 1
    let current = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.caretDelay) { [weak self] in
      guard let self = self, self.generation == current else { return }
      self.present(kind, held: held, client: client)
    }
  }

  func hide() {
    generation += 1
    if panel.isVisible {
      panel.orderOut(nil)
    }
  }

  private func present(_ kind: InputModeKind, held: Bool, client: IMKTextInput) {
    var caret = NSRect.zero
    _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
    // 커서 위치를 알려주지 않는 앱에서는 엉뚱한 곳에 띄우지 않는다.
    guard caret.height > 0,
      let screen = NSScreen.screens.first(where: {
        $0.frame.contains(NSPoint(x: caret.minX, y: caret.midY))
      })
    else {
      panel.orderOut(nil)
      return
    }

    let style = InputModeBadgeStyle(kind)
    badge.style = style
    panel.level = NSWindow.Level(rawValue: Int(client.windowLevel()) + 1)
    panel.setFrame(
      NSRect(
        origin: Self.origin(caret: caret, size: style.size, visibleFrame: screen.visibleFrame),
        size: style.size),
      display: true)
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      panel.animator().alphaValue = 1
    }
    panel.orderFrontRegardless()

    guard !held else { return }
    let current = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self] in
      guard let self = self, self.generation == current else { return }
      self.fadeOut()
    }
  }

  private func fadeOut() {
    let current = generation
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = Self.fadeDuration
        panel.animator().alphaValue = 0
      },
      completionHandler: { [weak self] in
        guard let self = self, self.generation == current else { return }
        self.panel.orderOut(nil)
      })
  }

  /// 기본은 커서 오른쪽 아래. 화면 아래로 벗어나면 커서 위로 옮긴다.
  static func origin(caret: NSRect, size: NSSize, visibleFrame: NSRect) -> NSPoint {
    let gap: CGFloat = 4
    var y = caret.minY - gap - size.height
    if y < visibleFrame.minY {
      y = caret.maxY + gap
    }
    let x = max(visibleFrame.minX, min(caret.minX + gap, visibleFrame.maxX - size.width))
    return NSPoint(x: x, y: y)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: badge.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: true)
    panel.contentView = badge
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }
}

private final class InputModeBadgeView: NSView {
  var style = InputModeBadgeStyle(.hangul) {
    didSet { needsDisplay = true }
  }

  override func draw(_: NSRect) {
    style.background.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()

    let text = NSAttributedString(
      string: style.label,
      attributes: [.font: style.font, .foregroundColor: NSColor.white])
    let textSize = text.size()
    text.draw(
      at: NSPoint(x: bounds.midX - textSize.width / 2, y: bounds.midY - textSize.height / 2))
  }
}
