import SwiftUI
import UIKit

// Preferences of the connected Magpie instance, not an iOS appearance override.
struct NativeWebAppearance: Equatable {
  enum Theme: String, CaseIterable {
    case system, light, dark
    var title: String {
      switch self {
      case .system: return "跟随系统"
      case .light: return "浅色"
      case .dark: return "深色"
      }
    }
  }

  enum Contrast: String, CaseIterable {
    case system = "", normal, more
    var title: String {
      switch self {
      case .system: return "跟随系统"
      case .normal: return "标准"
      case .more: return "增强"
      }
    }
  }

  enum Language: String, CaseIterable {
    case system, en, zh
    case traditionalChinese = "zh-TW"
    case ja, de, ko
    var title: String {
      switch self {
      case .system: return "跟随系统"
      case .en: return "English"
      case .zh: return "简体中文"
      case .traditionalChinese: return "繁體中文"
      case .ja: return "日本語"
      case .de: return "Deutsch"
      case .ko: return "한국어"
      }
    }
  }

  var theme: Theme
  var contrast: Contrast
  var language: Language
  var accent: String

  init?(_ response: Any) {
    guard let object = response as? [String: Any],
          let name = object["theme"] as? String, let theme = Theme(rawValue: name),
          let level = (object["contrast"] ?? "") as? String, let contrast = Contrast(rawValue: level),
          let languageName = (object["lang"] ?? "system") as? String, let language = Language(rawValue: languageName),
          let color = (object["accent"] ?? "") as? String, Self.isValidAccent(color) else { return nil }
    self.theme = theme
    self.contrast = contrast
    self.language = language
    self.accent = color.lowercased()
  }

  static func isValidAccent(_ text: String) -> Bool {
    if text.isEmpty { return true }
    let bytes = text.utf8
    return bytes.count == 7 && bytes.first == 35 && bytes.dropFirst().allSatisfy {
      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
    }
  }

  // Same presets as the pinned appearance.js. Empty restores the server default.
  static let presets: [(hex: String, title: String)] = [
    ("", "默认"), ("#2563eb", "蓝色"), ("#0d9488", "青色"), ("#16a34a", "绿色"),
    ("#ea580c", "橙色"), ("#db2777", "粉色"), ("#52525b", "石墨色")
  ]

  var accentTitle: String {
    Self.presets.first(where: { $0.hex == accent })?.title ?? accent.uppercased()
  }
}

private extension NativeWebAppearance {
  static func swatch(_ hex: String) -> Color {
    let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0x4f46e5
    return Color(.sRGB, red: Double(rgb >> 16) / 255,
                 green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
  }

  static func hex(_ color: Color) -> String? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let components = UIColor(color).cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
          components.count >= 3, components.prefix(3).allSatisfy({ $0.isFinite }) else { return nil }
    return "#" + components.prefix(3).map { String(format: "%02x", Int((max(0, min(1, $0)) * 255).rounded())) }.joined()
  }
}

struct NativeWebAppearanceRow: View {
  let appearance: NativeWebAppearance
  let edit: () -> Void

  var body: some View {
    Button(action: edit) {
      HStack(spacing: 12) {
        Image(systemName: "paintpalette.fill")
          .font(.title3).foregroundStyle(NativeWebAppearance.swatch(appearance.accent))
          .frame(width: 40, height: 40)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("网页外观与语言").font(.subheadline.weight(.semibold))
          Text("\(appearance.theme.title) · \(appearance.language.title) · 对比度：\(appearance.contrast.title) · \(appearance.accentTitle)")
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      .padding(13)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("magpie.native.settings.appearance")
  }
}

@MainActor
private final class NativeWebAppearanceDraft: ObservableObject {
  let original: NativeWebAppearance
  @Published var selection: NativeWebAppearance
  @Published var message: String?

  init(_ current: NativeWebAppearance) {
    original = current
    selection = current
  }
}

struct NativeWebAppearanceEditor: View {
  @ObservedObject private var page: NativeAdminPageModel
  @StateObject private var draft: NativeWebAppearanceDraft
  private let close: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  init(page: NativeAdminPageModel, current: NativeWebAppearance, close: @escaping () -> Void) {
    self.page = page
    _draft = StateObject(wrappedValue: NativeWebAppearanceDraft(current))
    self.close = close
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          option("主题", id: "theme", selection: $draft.selection.theme,
                 choices: NativeWebAppearance.Theme.allCases, title: { $0.title })
          option("对比度", id: "contrast", selection: $draft.selection.contrast,
                 choices: NativeWebAppearance.Contrast.allCases, title: { $0.title })
        } footer: {
          Text("更改保存在当前 Magpie 实例上。已打开的原版页面可能需要刷新后才会显示新外观。")
        }
        Section {
          Picker("网页语言", selection: $draft.selection.language) {
            ForEach(NativeWebAppearance.Language.allCases, id: \.self) { language in
              Text(language.title).tag(language)
            }
          }
          .pickerStyle(.menu)
          .accessibilityIdentifier("magpie.native.settings.language")
        } footer: {
          Text("此设置会影响当前 Magpie 网页与托盘提示语言。")
        }
        Section("强调色") {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 6) {
            ForEach(NativeWebAppearance.presets.indices, id: \.self) { index in
              let preset = NativeWebAppearance.presets[index]
              swatchButton(hex: preset.hex, title: preset.title)
            }
          }
          ColorPicker(selection: Binding(
            get: { NativeWebAppearance.swatch(draft.selection.accent) },
            set: { if let hex = NativeWebAppearance.hex($0) { draft.selection.accent = hex } }
          ), supportsOpacity: false) {
            VStack(alignment: .leading, spacing: 3) {
              Text("自选颜色")
              Text(draft.selection.accentTitle).font(.caption).foregroundStyle(.secondary)
            }
          }
          .accessibilityIdentifier("magpie.native.settings.accent.custom")
        }
        if let message = draft.message {
          Text(message).foregroundStyle(.red).font(.callout)
        }
      }
      .disabled(page.isSavingSettings)
      .navigationTitle("网页外观")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消", action: close)
            .disabled(page.isSavingSettings)
            .accessibilityIdentifier("magpie.native.settings.appearance.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            Task {
              draft.message = nil
              if let failure = await page.saveSettings(.appearance(from: draft.original, to: draft.selection)) {
                draft.message = failure
              } else {
                close()
              }
            }
          } label: {
            if page.isSavingSettings { ProgressView() } else { Text("保存") }
          }
          .disabled(page.isSavingSettings || draft.original == draft.selection)
          .accessibilityIdentifier("magpie.native.settings.appearance.save")
        }
      }
      .interactiveDismissDisabled(page.isSavingSettings)
    }
  }

  @ViewBuilder
  private func option<T: Hashable>(_ name: String, id: String, selection: Binding<T>,
                                    choices: [T], title: @escaping (T) -> String) -> some View {
    let picker = Picker(name, selection: selection) {
      ForEach(choices, id: \.self) { item in Text(title(item)).tag(item) }
    }
    .accessibilityIdentifier("magpie.native.settings.\(id)")
    if typeSize.isAccessibilitySize {
      picker.pickerStyle(.menu)
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Text(name).font(.subheadline.weight(.medium))
        picker.pickerStyle(.segmented)
      }
      .padding(.vertical, 4)
    }
  }

  private func swatchButton(hex: String, title: String) -> some View {
    let selected = draft.selection.accent == hex
    return Button { draft.selection.accent = hex } label: {
      Circle().fill(NativeWebAppearance.swatch(hex))
        .frame(width: 32, height: 32)
        .overlay {
          if selected {
            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
              .frame(width: 21, height: 21).background(.black.opacity(0.72), in: Circle())
          }
        }
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("magpie.native.settings.accent.\(hex.isEmpty ? "default" : String(hex.dropFirst()))")
  }
}
