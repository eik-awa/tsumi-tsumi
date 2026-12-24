import UIKit

/// タイトルの「ブロックの色」で開く画面。開いている色は押すと使い、まだの色は動画を見ると開く。
final class BlockThemeOverlay: UIView {

    private let dim = UIView()
    private let card = UIView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private var rows: [(theme: BlockTheme, button: UIButton, swatch: UIImageView, name: UILabel, state: UILabel)] = []

    private let store: BlockThemeStore
    private let cream = UIColor(red: 1, green: 248/255, blue: 236/255, alpha: 1)
    private let accent = UIColor(red: 1, green: 233/255, blue: 184/255, alpha: 1)

    var onClose: (() -> Void)?
    /// 開いている色を選び直したとき。
    var onSelect: ((BlockTheme) -> Void)?
    /// まだの色が押されたとき。動画を見終えたら completion(true) を呼んでもらう。
    var onUnlockRequest: ((BlockTheme, _ completion: @escaping (Bool) -> Void) -> Void)?

    /// 動画を待っている間は、ほかの色を押せないようにする(二度押しで動画が重ならないように)。
    private var isWaitingForVideo = false

    init(frame: CGRect, store: BlockThemeStore = .shared) {
        self.store = store
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        self.store = .shared
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        dim.backgroundColor = UIColor(white: 0, alpha: 0.55)
        dim.frame = bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(dim)
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeTapped)))

        card.backgroundColor = UIColor(red: 27/255, green: 34/255, blue: 71/255, alpha: 0.98)
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1
        card.layer.borderColor = cream.withAlphaComponent(0.18).cgColor
        addSubview(card)

        titleLabel.text = "ブロックの色"
        titleLabel.textColor = cream
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textAlignment = .center
        card.addSubview(titleLabel)

        noteLabel.text = "動画を1回見ると、その色はずっと使えます"
        noteLabel.textColor = cream.withAlphaComponent(0.6)
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textAlignment = .center
        noteLabel.adjustsFontSizeToFitWidth = true
        noteLabel.minimumScaleFactor = 0.8
        card.addSubview(noteLabel)

        for theme in BlockTheme.all {
            let button = UIButton(type: .custom)
            button.layer.cornerRadius = 10
            button.layer.borderWidth = 1
            button.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
            button.accessibilityLabel = theme.name

            let swatch = UIImageView(image: Self.swatchImage(theme))
            swatch.isUserInteractionEnabled = false
            button.addSubview(swatch)

            let name = UILabel()
            name.text = theme.name
            name.textColor = cream
            name.font = .systemFont(ofSize: 15, weight: .semibold)
            name.isUserInteractionEnabled = false
            button.addSubview(name)

            let state = UILabel()
            state.font = .systemFont(ofSize: 12, weight: .medium)
            state.textAlignment = .right
            state.isUserInteractionEnabled = false
            button.addSubview(state)

            card.addSubview(button)
            rows.append((theme, button, swatch, name, state))
        }

        closeButton.setTitle("閉じる", for: .normal)
        closeButton.setTitleColor(cream, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        closeButton.layer.cornerRadius = 10
        closeButton.layer.borderWidth = 1
        closeButton.layer.borderColor = cream.withAlphaComponent(0.4).cgColor
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        card.addSubview(closeButton)

        refresh()
    }

    /// 行ごとの「使用中/使う/動画を見て使う」を今の記録に合わせる。
    func refresh(message: String? = nil) {
        let selected = store.selected
        for row in rows {
            let unlocked = store.isUnlocked(row.theme)
            let isSelected = row.theme == selected
            row.state.text = isSelected ? "使用中" : unlocked ? "使う" : "▶ 動画を見て使う"
            row.state.textColor = isSelected ? accent : unlocked ? cream.withAlphaComponent(0.8) : accent.withAlphaComponent(0.9)
            row.button.layer.borderColor = (isSelected ? accent : cream.withAlphaComponent(0.22)).cgColor
            row.button.backgroundColor = isSelected ? accent.withAlphaComponent(0.10) : .clear
            row.button.alpha = isWaitingForVideo ? 0.6 : 1
        }
        noteLabel.text = message ?? "動画を1回見ると、その色はずっと使えます"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w: CGFloat = min(bounds.width - 48, 320)
        let rowH: CGFloat = 46, gap: CGFloat = 8
        let listTop: CGFloat = 84
        let listH = CGFloat(rows.count) * rowH + CGFloat(rows.count - 1) * gap
        let h = min(listTop + listH + 20 + 44 + 16, bounds.height - 40)
        card.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        titleLabel.frame = CGRect(x: 0, y: 18, width: w, height: 30)
        noteLabel.frame = CGRect(x: 16, y: 50, width: w - 32, height: 18)

        // 横向きで高さが足りないときは行を詰める。
        let available = h - listTop - 20 - 44 - 16
        let scale = min(1, available / listH)
        let rH = rowH * scale, g = gap * scale
        for (i, row) in rows.enumerated() {
            let y = listTop + CGFloat(i) * (rH + g)
            row.button.frame = CGRect(x: 20, y: y, width: w - 40, height: rH)
            let sw = row.swatch.image?.size ?? .zero
            row.swatch.frame = CGRect(x: 12, y: (rH - sw.height) / 2, width: sw.width, height: sw.height)
            row.name.frame = CGRect(x: 12 + sw.width + 12, y: 0, width: 90, height: rH)
            row.state.frame = CGRect(x: w - 40 - 12 - 130, y: 0, width: 130, height: rH)
        }
        closeButton.frame = CGRect(x: 24, y: h - 60, width: w - 48, height: 44)
    }

    @objc private func rowTapped(_ sender: UIButton) {
        guard !isWaitingForVideo, let row = rows.first(where: { $0.button === sender }) else { return }
        let theme = row.theme
        if store.isUnlocked(theme) {
            store.select(theme)
            onSelect?(theme)
            refresh()
            return
        }
        isWaitingForVideo = true
        refresh(message: "動画を読み込んでいます…")
        onUnlockRequest?(theme) { [weak self] success in
            guard let self else { return }
            self.isWaitingForVideo = false
            if success {
                self.store.unlock(theme)
                self.store.select(theme)
                self.onSelect?(theme)
                self.refresh(message: "「\(theme.name)」が使えるようになりました")
            } else {
                self.refresh(message: "動画を最後まで見られませんでした。少し待ってからどうぞ")
            }
        }
    }

    @objc private func closeTapped() {
        guard !isWaitingForVideo else { return }
        onClose?()
    }

    /// 色の見本: 段ごとの色を少しずつずらした小さな四角を4つ並べる。
    private static func swatchImage(_ theme: BlockTheme) -> UIImage {
        let cell: CGFloat = 14, gap: CGFloat = 3, count = 4
        let size = CGSize(width: CGFloat(count) * cell + CGFloat(count - 1) * gap, height: cell)
        // 「たそがれ」は1回ごとに色が変わるので、見本は夕方の色から始める。
        let hue0: CGFloat = 20
        return UIGraphicsImageRenderer(size: size).image { ctx in
            for i in 0..<count {
                let idx = i * 3
                let color = theme.colors(hue: theme.hue(idx: idx, hue0: hue0)).top
                ctx.cgContext.setFillColor(color)
                let r = CGRect(x: CGFloat(i) * (cell + gap), y: 0, width: cell, height: cell)
                ctx.cgContext.addPath(UIBezierPath(roundedRect: r, cornerRadius: 3).cgPath)
                ctx.cgContext.fillPath()
            }
        }
    }
}
