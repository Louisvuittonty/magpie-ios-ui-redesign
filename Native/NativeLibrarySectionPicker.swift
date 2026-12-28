import SwiftUI

// The compact strip and the directory share the same titles, order and API keys.
struct NativeLibrarySection: Identifiable {
  let id: String
  let title: String
  let symbol: String

  static let all: [Self] = [
    Self(id: "agents", title: "智能体", symbol: "person.2"),
    Self(id: "skills", title: "技能", symbol: "sparkles"),
    Self(id: "servers", title: "MCP 服务", symbol: "server.rack"),
    Self(id: "rules", title: "规则", symbol: "checklist"),
    Self(id: "hooks", title: "钩子", symbol: "link"),
    Self(id: "skillGroups", title: "技能分组", symbol: "square.stack"),
    Self(id: "env", title: "环境变量", symbol: "slider.horizontal.3"),
    Self(id: "subagents", title: "子智能体", symbol: "person.2.badge.gearshape"),
    Self(id: "commands", title: "斜杠命令", symbol: "terminal"),
    Self(id: "plugins", title: "插件", symbol: "puzzlepiece.extension"),
    Self(id: "projects", title: "项目", symbol: "folder"),
    Self(id: "foundSkills", title: "发现技能", symbol: "star"),
    Self(id: "foundServers", title: "发现服务", symbol: "network"),
    Self(id: "foundHooks", title: "发现钩子", symbol: "point.3.connected.trianglepath.dotted"),
    Self(id: "sameNameSkills", title: "重名技能", symbol: "square.on.square"),
    Self(id: "instructions", title: "指令", symbol: "text.alignleft"),
    Self(id: "memory", title: "记忆", symbol: "brain.head.profile")
  ]
}

struct NativeLibrarySectionPicker: View {
  let selection: String
  let select: (String) -> Void
  @State private var showingDirectory = false
  @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 96

  var body: some View {
    HStack(spacing: 10) {
      ScrollViewReader { reader in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(NativeLibrarySection.all) { section in
              let current = selection == section.id
              Button { select(section.id) } label: {
                Text(section.title)
                  .font(.subheadline.weight(.medium))
                  .padding(.horizontal, 13)
                  .frame(minHeight: 44)
                  .foregroundStyle(current ? Color.white : Color.primary)
                  .background(current ? Color.accentColor : Color.clear, in: Capsule())
                  .magpieGlassOverlay(in: Capsule())
                  .contentShape(Capsule())
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("magpie.native.library.section.\(section.id)")
              .accessibilityAddTraits(current ? .isSelected : [])
              .id(section.id)
            }
          }
          .padding(.vertical, 2)
        }
        .accessibilityIdentifier("magpie.native.library.sections")
        .accessibilityLabel("资源库类别")
        .magpieOnChange(of: selection, initial: true) { _, id in
          reader.scrollTo(id, anchor: .center)
        }
      }
      Button { showingDirectory = true } label: {
        Image(systemName: "square.grid.2x2")
          .font(.headline)
          .frame(width: 44, height: 44)
          .contentShape(Circle())
          .magpieFloatingControl()
      }
      .buttonStyle(.plain)
      .accessibilityLabel("全部分区")
      .accessibilityValue(Text(NativeLibrarySection.all.first { $0.id == selection }?.title ?? ""))
      .accessibilityIdentifier("magpie.native.library.directory.open")
    }
    .sheet(isPresented: $showingDirectory) {
      NavigationStack {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
            ForEach(NativeLibrarySection.all) { section in
              tile(section)
            }
          }
          .padding(16)
        }
        .accessibilityIdentifier("magpie.native.library.directory.grid")
        .navigationTitle("资源库分区")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingDirectory = false }
              .accessibilityIdentifier("magpie.native.library.directory.cancel")
          }
        }
      }
      .magpieSheet()
      .presentationDragIndicator(.visible)
    }
  }

  private func tile(_ section: NativeLibrarySection) -> some View {
    let current = selection == section.id
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return Button {
      showingDirectory = false
      select(section.id)
    } label: {
      VStack(spacing: 8) {
        Image(systemName: current ? "checkmark.circle.fill" : section.symbol)
          .font(.title3)
          .foregroundStyle(Color.accentColor)
        Text(section.title)
          .font(.subheadline.weight(.medium))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: 76)
      .background(current ? Color.accentColor.opacity(0.12) : NativePalette.card, in: shape)
      .overlay(shape.stroke(current ? Color.accentColor : Color.clear, lineWidth: 1.5))
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(section.title))
    .accessibilityAddTraits(current ? .isSelected : [])
    .accessibilityIdentifier("magpie.native.library.directory.\(section.id)")
  }
}
