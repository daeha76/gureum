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

/// 배지의 모양. macOS가 커서에 붙이는 Caps Lock 표시와 어울리게 맞추며, 여기에서만 정한다.
enum InputModeBadgeStyle {
  static let size = NSSize(width: 30, height: 23)
  static let foreground = NSColor.white
  /// 커서와 배지 사이의 세로 간격
  static let caretGap: CGFloat = 4
  /// Caps Lock이 켜져 있을 때 macOS 표시를 피해 옆으로 옮기는 거리
  static let capsLockOffset: CGFloat = 34
  static let fadeInDuration: TimeInterval = 0.1
  static let fadeOutDuration: TimeInterval = 0.2

  static var background: NSColor {
    if #available(macOS 10.14, *) {
      return .controlAccentColor
    } else {
      return .alternateSelectedControlColor
    }
  }

  /// 대문자는 소문자보다 크고 굵게 하여 바로 구분되게 한다.
  static func font(_ kind: InputModeKind) -> NSFont {
    switch kind {
    case .hangul: return .systemFont(ofSize: 13, weight: .medium)
    case .romanLowercase: return .systemFont(ofSize: 14, weight: .medium)
    case .romanUppercase: return .systemFont(ofSize: 16, weight: .bold)
    }
  }

  static func label(_ kind: InputModeKind) -> String {
    switch kind {
    case .hangul: return "한"
    case .romanLowercase: return "a"
    case .romanUppercase: return "A"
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
  /// 앱이 글자를 반영한 뒤의 커서 위치를 얻기 위한 지연 시간
  private static let caretDelay: TimeInterval = 0.03

  private lazy var badge = InputModeBadgeView(
    frame: NSRect(origin: .zero, size: InputModeBadgeStyle.size))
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

    badge.kind = kind
    panel.level = NSWindow.Level(rawValue: Int(client.windowLevel()) + 1)
    panel.setFrameOrigin(
      Self.origin(
        caret: caret, size: InputModeBadgeStyle.size, visibleFrame: screen.visibleFrame,
        avoidsCapsLock: NSEvent.modifierFlags.contains(.capsLock)))
    if !panel.isVisible {
      setAlpha(0, duration: 0)
      panel.orderFrontRegardless()
    }
    setAlpha(1, duration: InputModeBadgeStyle.fadeInDuration)

    guard !held else { return }
    let current = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self] in
      guard let self = self, self.generation == current else { return }
      self.fadeOut()
    }
  }

  private func fadeOut() {
    let current = generation
    setAlpha(0, duration: InputModeBadgeStyle.fadeOutDuration) { [weak self] in
      guard let self = self, self.generation == current else { return }
      self.panel.orderOut(nil)
    }
  }

  /// '동작 줄이기'가 켜져 있으면 바로 바꾼다.
  private func setAlpha(
    _ alpha: CGFloat, duration: TimeInterval, completion: (() -> Void)? = nil
  ) {
    let reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = reducesMotion ? 0 : duration
        panel.animator().alphaValue = alpha
      }, completionHandler: completion)
  }

  /// 기본은 커서 바로 아래 가운데. 화면 아래로 벗어나면 커서 위로, 좌우로 벗어나면 화면 안으로 옮긴다.
  /// - Parameter avoidsCapsLock: 같은 자리에 뜨는 macOS의 Caps Lock 표시를 피해 옆에 둘지 여부.
  static func origin(
    caret: NSRect, size: NSSize, visibleFrame: NSRect, avoidsCapsLock: Bool
  ) -> NSPoint {
    var y = caret.minY - InputModeBadgeStyle.caretGap - size.height
    if y < visibleFrame.minY {
      y = caret.maxY + InputModeBadgeStyle.caretGap
    }
    let maxX = visibleFrame.maxX - size.width
    var x = max(visibleFrame.minX, min(caret.midX - size.width / 2, maxX))
    if avoidsCapsLock {
      let offset = InputModeBadgeStyle.capsLockOffset
      x += x + offset <= maxX ? offset : -offset
    }
    return NSPoint(x: x, y: y)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: badge.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: true)
    panel.contentView = badge
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    // 입력을 시작하면 바로 사라지도록 시스템의 창 애니메이션을 끈다.
    panel.animationBehavior = .none
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }
}

final class InputModeBadgeView: NSView {
  var kind = InputModeKind.hangul {
    didSet { needsDisplay = true }
  }

  override func draw(_: NSRect) {
    let radius = bounds.height / 2
    InputModeBadgeStyle.background.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(
        string: InputModeBadgeStyle.label(kind),
        attributes: [
          .font: InputModeBadgeStyle.font(kind), .foregroundColor: InputModeBadgeStyle.foreground,
        ]))
    // 줄 높이가 아니라 실제 글자 모양을 기준으로 가운데에 놓는다.
    let glyph = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textPosition = CGPoint(x: bounds.midX - glyph.midX, y: bounds.midY - glyph.midY)
    CTLineDraw(line, context)
  }
}
