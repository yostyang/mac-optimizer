import AppKit
import SwiftUI

@MainActor
enum V232Tests {
    private static func lum(_ color: Color, _ appearance: NSAppearance.Name) -> Double {
        var result = 0.0
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            if let c = NSColor(color).usingColorSpace(.sRGB) {
                result = MOTests.lum(c)
            }
        }
        return result
    }

    static func tests() {
        MOTests.sec("2.32.0 色彩明度提升与深色层级扶正")
        let sDark = lum(DS.sidebar, .darkAqua)
        let wDark = lum(DS.window, .darkAqua)
        let cDark = lum(DS.card, .darkAqua)
        let rDark = lum(DS.raised, .darkAqua)
        MOTests.check(sDark < wDark && wDark < cDark && cDark < rDark,
                      "深色模式严格满足 sidebar < window < card < raised 正向明度阶梯",
                      String(format: "%.3f < %.3f < %.3f < %.3f", sDark, wDark, cDark, rDark))

        let wLight = lum(DS.window, .aqua)
        let cLight = lum(DS.card, .aqua)
        MOTests.check(wLight < cLight, "浅色模式卡片明度高于窗口背景", String(format: "%.3f < %.3f", wLight, cLight))

        MOTests.check(lum(DS.vivid(DS.metric.cpu), .aqua) > lum(DS.metric.cpu, .aqua),
                      "浅色 CPU 图形色明度高于文字标签色")
        MOTests.check(lum(DS.vivid(warn), .aqua) > lum(DS.text.warn, .aqua),
                      "浅色注意图形色明度高于深褐文字承载色")
    }
}
