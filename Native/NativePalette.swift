import SwiftUI
import UIKit
import WebKit

enum NativePalette {
  static let startingSymbol = symbol("arrow.trianglehead.2.clockwise", fallback: "arrow.triangle.2.circlepath")
  static let accountSymbol = symbol("person.2.crop.square.stack", fallback: "person.2")

  private static func symbol(_ name: String, fallback: String) -> String {
    UIImage(systemName: name) == nil ? fallback : name
  }

  static let uiBackground: UIColor = adaptive(light: 0xF4F4F6, dark: 0x1A1A1E)
  static let background: Color = Color(uiColor: uiBackground)
  static let card: Color = Color(uiColor: adaptive(light: 0xFFFFFF, dark: 0x232327))
  static let inset: Color = Color(uiColor: adaptive(light: 0xF8F8FA, dark: 0x1F1F23))

  private static func adaptive(light: UInt32, dark: UInt32) -> UIColor {
    UIColor { traits in
      let rgb: UInt32 = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: 1
      )
    }
  }
}

extension View {
  func magpiePage() -> some View {
    self
      .scrollContentBackground(.hidden)
      .background(NativePalette.background.ignoresSafeArea())
  }

  @ViewBuilder
  func magpieGlassSurface<S: Shape>(in shape: S) -> some View {
    if #available(iOS 26.0, *) {
      self
        .background(.regularMaterial, in: shape)
        .overlay(shape.stroke(.white.opacity(0.42), lineWidth: 0.7))
        .glassEffect(.regular, in: shape)
    } else {
      self
        .background(NativePalette.card, in: shape)
        .overlay(shape.stroke(Color.primary.opacity(0.055), lineWidth: 1))
    }
  }

  @ViewBuilder
  func magpieGlassOverlay<S: Shape>(in shape: S) -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular, in: shape)
    } else {
      self.overlay(shape.stroke(Color.primary.opacity(0.045), lineWidth: 1))
    }
  }

  @ViewBuilder
  func magpieFloatingControl() -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular.interactive(), in: Circle())
    } else {
      self.background(.regularMaterial, in: Circle())
    }
  }

  @ViewBuilder
  func magpieTabBehavior() -> some View {
    if #available(iOS 26.0, *) {
      self.tabBarMinimizeBehavior(.onScrollDown)
    } else {
      self
    }
  }

  @ViewBuilder
  func magpieSheet() -> some View {
    let sheet = self.background(NativePalette.background.ignoresSafeArea())
    if #available(iOS 16.4, *) {
      sheet.presentationBackground(NativePalette.background)
    } else {
      sheet
    }
  }
}

enum NativePageTheme: String {
  case system, light, dark

  var scheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }

  static let channel: String = "magpiePageAppearance"
  static let script: String = """
  (() => {
    const root = document.documentElement
    if (!root || !document.body?.matches('body.web.window')) return
    const report = () => {
      const theme = root.dataset.theme
      window.webkit.messageHandlers.magpiePageAppearance.postMessage(theme === 'dark' || theme === 'light' ? theme : 'system')
    }
    const observer = new MutationObserver(report)
    observer.observe(root, {attributes: true, attributeFilter: ['data-theme']})
    report()
    window.addEventListener('pageshow', report)
  })()
  """
}
