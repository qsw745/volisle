import SwiftUI

// swiftc -parse-as-library scripts/test-interface-typography.swift \
//   apps/macos/Sources/Volisle/InterfaceTypography.swift -o /tmp/test-interface-typography
@MainActor private final class Reading {
    var style: InterfaceTypography?
}

private struct Sample: View {
    @Environment(\.interfaceTypography) private var style
    let reading: Reading

    var body: some View {
        let _ = reading.style = style
        Text("移动硬盘 · NTFS 123").readingFont(.body)
    }
}

@main struct InterfaceTypographyTests {
    @MainActor static func main() {
        // Use real SwiftUI preferences without changing the installed app or any user settings.
        let domain = "volisle-typography-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }

        func height(expected: InterfaceTypography) -> CGFloat {
            let reading = Reading()
            let body = Sample(reading: reading).interfaceStyle().defaultAppStorage(prefs)
            let size = NSHostingView(rootView: body).fittingSize
            precondition(reading.style == expected, "字体偏好未正确应用")
            return size.height
        }

        let preferred = InterfaceTypography(family: "PingFang SC", size: .large, weight: .medium)
        precondition(height(expected: preferred) > 0)
        precondition(ReadingSize.allCases.map(\.rawValue) == Array(12...20))
        precondition([ReadingSize.small, .standard, .large, .extraLarge].map(\.rawValue) == [13, 14, 16, 18])
        let weights: [ReadingWeight] = [.regular, .medium, .bold]
        precondition(weights.map(\.rawValue) == [0, 1, 2])
        for family in ["", "PingFang SC", "Helvetica Neue"] {
            prefs.set(family, forKey: "interfaceFontFamily")
            for weight in weights {
                prefs.set(weight.rawValue, forKey: "interfaceFontWeight")
                var heights: [CGFloat] = []
                for size in ReadingSize.allCases {
                    prefs.set(size.rawValue, forKey: "interfaceReadingSize")
                    let style = InterfaceTypography(family: family, size: size, weight: weight)
                    heights.append(height(expected: style))
                    precondition(size.shifted(by: 1).rawValue == min(20, size.rawValue + 1))
                    precondition(size.shifted(by: -1).rawValue == max(12, size.rawValue - 1))
                }
                precondition(heights.last! > heights.first! && heights.sorted() == heights)
            }
        }
        print("字体默认值、偏好兼容、字号边界与 81 种组合通过")
    }
}
