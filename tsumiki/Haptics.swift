import UIKit

/// ブロックを置いたとき・崩れたときの振動。端末の「システムの触覚」が切れていれば iOS が出さない。
enum Haptics {
    enum Kind: Equatable {
        /// ふつうに置いた(ずれて少し欠けた)
        case place
        /// PERFECT。combo は連続の回数(1 から)
        case perfect(combo: Int)
        /// 崩れて終わった
        case fail
    }

    /// PERFECT の連続ほど強く。1回目は 0.55、そこから少しずつ上げて 5 回目で頭打ち(1.0)。
    static func intensity(combo: Int) -> CGFloat {
        let c = max(1, combo)
        return min(1.0, 0.55 + CGFloat(c - 1) * 0.1125)
    }

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let notice = UINotificationFeedbackGenerator()

    /// 次の振動を遅れなく出せるよう、遊び始めに呼ぶ。
    static func prepare() {
        light.prepare()
        rigid.prepare()
        notice.prepare()
    }

    static func play(_ kind: Kind) {
        switch kind {
        case .place:
            light.impactOccurred(intensity: 0.7)
            light.prepare()
        case .perfect(let combo):
            rigid.impactOccurred(intensity: intensity(combo: combo))
            rigid.prepare()
        case .fail:
            notice.notificationOccurred(.error)
        }
    }
}
