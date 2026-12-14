import SwiftUI
import AppKit

enum ReadingSize: Int, CaseIterable {
    // The raw numbers are the stored point sizes, including the four original presets.
    case minimum = 12, small, standard, fifteen, large, seventeen, extraLarge, nineteen, maximum

    func shifted(by offset: Int) -> Self {
        Self(rawValue: min(Self.maximum.rawValue, max(Self.minimum.rawValue, rawValue + offset))) ?? self
    }
}

enum ReadingWeight: Int { case regular, medium, bold }

struct InterfaceTypography: Equatable {
    enum Role { case title, title2, headline, body, callout, caption, log }
    static let preferred = InterfaceTypography(family: "PingFang SC", size: .large, weight: .medium)
    var family: String
    var size: ReadingSize
    var weight: ReadingWeight

    func font(_ role: Role, emphasis: Font.Weight? = nil) -> Font {
        let base = CGFloat(size.rawValue)
        let points: CGFloat = switch role {
        case .title: base + 10
        case .title2: base + 4
        case .body, .headline: base
        case .callout, .log: base - 1
        case .caption: base - 2
        }
        let normal: Font.Weight = switch weight {
        case .regular: .regular
        case .medium: .medium
        case .bold: .bold
        }
        let highlighted = role == .headline || role == .title || role == .title2
        let face: Font.Weight = weight == .bold ? .bold : emphasis ?? (highlighted ? .semibold : normal)
        if role == .log { return .system(size: points, weight: normal, design: .monospaced) }
        if family.isEmpty { return .system(size: points, weight: face) }
        return .custom(family, fixedSize: points).weight(face)
    }
}

extension EnvironmentValues {
    @Entry var interfaceTypography = InterfaceTypography.preferred
}

private struct InterfaceStyle: ViewModifier {
    @AppStorage("interfaceFontFamily") private var family = InterfaceTypography.preferred.family
    @AppStorage("interfaceReadingSize") private var size = InterfaceTypography.preferred.size
    @AppStorage("interfaceFontWeight") private var weight = InterfaceTypography.preferred.weight

    func body(content: Content) -> some View {
        let style = InterfaceTypography(family: family, size: size, weight: weight)
        content.environment(\.interfaceTypography, style).font(style.font(.body))
    }
}

private struct TextStyleModifier: ViewModifier {
    @Environment(\.interfaceTypography) private var style
    let role: InterfaceTypography.Role
    let emphasis: Font.Weight?
    func body(content: Content) -> some View {
        content.font(style.font(role, emphasis: emphasis))
    }
}

extension View {
    func interfaceStyle() -> some View { modifier(InterfaceStyle()) }
    func readingFont(_ role: InterfaceTypography.Role, weight: Font.Weight? = nil) -> some View {
        modifier(TextStyleModifier(role: role, emphasis: weight))
    }
}

struct ReadingCommands: Commands {
    @AppStorage("interfaceReadingSize") private var size = InterfaceTypography.preferred.size
    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("放大文字") { size = size.shifted(by: 1) }
                .keyboardShortcut("+").disabled(size == .maximum)
            Button("缩小文字") { size = size.shifted(by: -1) }
                .keyboardShortcut("-").disabled(size == .minimum)
            Button("默认字号") { size = InterfaceTypography.preferred.size }.keyboardShortcut("0")
        }
    }
}

struct TypographyControls: View {
    @AppStorage("interfaceFontFamily") private var family = InterfaceTypography.preferred.family
    @AppStorage("interfaceReadingSize") private var size = InterfaceTypography.preferred.size
    @AppStorage("interfaceFontWeight") private var weight = InterfaceTypography.preferred.weight
    // Enumerate fonts only when opening Appearance, never on the disk list.
    private static let families = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") && $0 != "PingFang SC" && $0 != "Apple Color Emoji" }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    var body: some View {
        Section("文字") {
            Picker("界面字体", selection: $family) {
                Text("系统默认").tag("")
                Text("苹方").tag("PingFang SC")
                Divider()
                ForEach(Self.families, id: \.self) { name in Text(verbatim: name).tag(name) }
            }
            .onAppear {
                if !family.isEmpty && family != "PingFang SC" && !Self.families.contains(family) { family = "" }
            }
            LabeledContent("字号") {
                HStack(spacing: 8) {
                    sizeButton("缩小文字", symbol: "minus", offset: -1)
                    Slider(value: Binding(
                        get: { Double(size.rawValue) },
                        set: { if let next = ReadingSize(rawValue: Int($0.rounded())) { size = next } }
                    ), in: Double(ReadingSize.minimum.rawValue)...Double(ReadingSize.maximum.rawValue), step: 1) {
                        Text("字号")
                    }
                    .labelsHidden()
                    .accessibilityValue(Text("\(size.rawValue) 磅"))
                    sizeButton("放大文字", symbol: "plus", offset: 1)
                    Menu {
                        preset("小", .small)
                        preset("标准", .standard)
                        preset("大", .large)
                        preset("特大", .extraLarge)
                    } label: {
                        Text("\(size.rawValue) 磅").monospacedDigit()
                    }
                    .fixedSize()
                }
                .frame(maxWidth: 280)
            }
            Picker("字重", selection: $weight) {
                Text("常规").tag(ReadingWeight.regular)
                Text("适中").tag(ReadingWeight.medium)
                Text("加粗").tag(ReadingWeight.bold)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.fill").font(.system(size: 24)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("移动硬盘").readingFont(.headline)
                    Text("NTFS · 可读写").readingFont(.callout).foregroundStyle(.secondary)
                }
                .help("字体预览")
                Spacer()
                Button("恢复默认字体") {
                    let defaults = InterfaceTypography.preferred
                    family = defaults.family
                    size = defaults.size
                    weight = defaults.weight
                }
                .buttonStyle(.link)
                .font(.body)
            }.padding(.vertical, 4)
        }
    }

    private func sizeButton(_ title: LocalizedStringKey, symbol: String, offset: Int) -> some View {
        Button { size = size.shifted(by: offset) } label: {
            Image(systemName: symbol).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .disabled(size == size.shifted(by: offset))
    }

    private func preset(_ title: LocalizedStringKey, _ value: ReadingSize) -> some View {
        Button { size = value } label: {
            if size == value { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}
