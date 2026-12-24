import CoreGraphics
import Foundation

/// ブロックの色の組み合わせ。見た目だけで、遊びの中身(大きさ・速さ・判定)には関わらない。
struct BlockTheme: Equatable {
    let id: String
    let name: String
    /// 色の始まり(度)。nil は「たそがれ」= 毎回ちがう色から始まる今までの色。
    let hueBase: CGFloat?
    /// hueBase から、この幅の中を段ごとに行き来する(度)。
    let hueSpan: CGFloat
    /// 鮮やかさ(今までの色は 0.52)。
    let saturation: CGFloat
    /// 明るさのずらし(今までの色は 0)。
    let lightShift: CGFloat

    /// 段 idx のブロックの色相。hue0 は「たそがれ」のときだけ使う(1回ごとにランダム)。
    func hue(idx: Int, hue0: CGFloat) -> CGFloat {
        guard let base = hueBase else {
            return (hue0 + CGFloat(idx) * 7).truncatingRemainder(dividingBy: 360)
        }
        // 段ごとに幅の中をゆっくり行き来する(同じ色が続かず、幅からはみ出さない)。
        let wave = 0.5 + 0.5 * sin(CGFloat(idx) * 0.42)
        let h = base + hueSpan * wave
        return (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// ブロックの上・右・左の面の色。「たそがれ」は今までと同じ値になる。
    func colors(hue: CGFloat) -> (top: CGColor, right: CGColor, left: CGColor) {
        (Self.hsl(hue, saturation, 0.64 + lightShift),
         Self.hsl(hue, max(0, saturation - 0.02), 0.49 + lightShift),
         Self.hsl(hue, saturation, 0.40 + lightShift))
    }

    static func hsl(_ h: CGFloat, _ s: CGFloat, _ l: CGFloat) -> CGColor {
        let hNorm = h / 360
        let c = (1 - abs(2 * l - 1)) * s
        let sector = hNorm * 6
        let x = c * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        switch Int(sector) {
        case 0: r = c; g = x
        case 1: r = x; g = c
        case 2: g = c; b = x
        case 3: g = x; b = c
        case 4: r = x; b = c
        default: r = c; b = x
        }
        return CGColor(red: r + m, green: g + m, blue: b + m, alpha: 1)
    }

    static let tasogare = BlockTheme(id: "tasogare", name: "たそがれ", hueBase: nil, hueSpan: 0, saturation: 0.52, lightShift: 0)

    /// 並び順もこのとおり。最初の「たそがれ」だけははじめから使える。
    static let all: [BlockTheme] = [
        tasogare,
        BlockTheme(id: "sakura", name: "さくら", hueBase: 322, hueSpan: 34, saturation: 0.50, lightShift: 0.05),
        BlockTheme(id: "wakaba", name: "わかば", hueBase: 78,  hueSpan: 62, saturation: 0.46, lightShift: 0.02),
        BlockTheme(id: "minamo", name: "みなも", hueBase: 178, hueSpan: 50, saturation: 0.50, lightShift: 0),
        BlockTheme(id: "kogane", name: "こがね", hueBase: 28,  hueSpan: 22, saturation: 0.62, lightShift: 0.02),
        BlockTheme(id: "sumi",   name: "すみ",   hueBase: 215, hueSpan: 20, saturation: 0.06, lightShift: -0.04),
    ]

    static func find(_ id: String) -> BlockTheme? { all.first { $0.id == id } }
}

/// 開いた色と、使っている色の記録(端末の UserDefaults)。
final class BlockThemeStore {
    static let shared = BlockThemeStore()

    static let selectedKey = "tsumiki.blockTheme"
    static let unlockedKey = "tsumiki.blockThemesUnlocked"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 使っている色。記録が無い・開いていない色を指しているときは「たそがれ」。
    var selected: BlockTheme {
        guard let id = defaults.string(forKey: Self.selectedKey),
              let theme = BlockTheme.find(id), isUnlocked(theme) else { return .tasogare }
        return theme
    }

    func isUnlocked(_ theme: BlockTheme) -> Bool {
        theme == .tasogare || unlockedIDs.contains(theme.id)
    }

    /// 動画を見終えたときに呼ぶ。開いた色はずっと使える。
    func unlock(_ theme: BlockTheme) {
        guard theme != .tasogare, !unlockedIDs.contains(theme.id) else { return }
        defaults.set(unlockedIDs + [theme.id], forKey: Self.unlockedKey)
    }

    /// 開いている色だけを選べる。選べたら true。
    @discardableResult
    func select(_ theme: BlockTheme) -> Bool {
        guard isUnlocked(theme) else { return false }
        defaults.set(theme.id, forKey: Self.selectedKey)
        return true
    }

    private var unlockedIDs: [String] {
        defaults.stringArray(forKey: Self.unlockedKey) ?? []
    }
}
