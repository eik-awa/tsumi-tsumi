import UIKit
import FirebaseAnalytics

/// 同じ開発者のほかのアプリ(設定の「ほかのアプリ」で紹介する)。
/// 説明は LP の紹介文をもとに短くしたもの。ダンジョンローグ・ひとふで勇者の設定と同じ文言。
struct OtherApp {
    let slug: String
    let name: String
    let genre: String
    let id: String
    let catchCopy: String

    var appStoreURL: URL { URL(string: "https://apps.apple.com/jp/app/id\(id)")! }

    static let all: [OtherApp] = [
        OtherApp(slug: "dungeon-rogue", name: "ダンジョンローグ", genre: "ローグライクRPG", id: "6788750579",
                 catchCopy: "倒れても武具を受け継いで挑む、ローグライクRPG"),
        OtherApp(slug: "deep-sea", name: "深海戦航", genre: "ローグライクRPG", id: "6833974033",
                 catchCopy: "潜るほど海が宇宙に変わる、ローグライクRPG"),
        OtherApp(slug: "hainomiya", name: "灰宮村", genre: "探索型ARGミステリー", id: "6795116686",
                 catchCopy: "古い検索エンジンで、村に封じられた謎を追う"),
        OtherApp(slug: "hitohude-hero", name: "ひとふで勇者", genre: "一筆書きパズルRPG", id: "6838216205",
                 catchCopy: "指一本でなぞって斬る、一筆書きパズルRPG"),
    ]
}

final class SettingsOverlay: UIView {

    private let dim = UIView()
    private let card = UIView()
    private let titleLabel = UILabel()

    private let bgmLabel = UILabel()
    private let bgmValueLabel = UILabel()
    private let bgmSlider = UISlider()

    private let seLabel = UILabel()
    private let seValueLabel = UILabel()
    private let seSlider = UISlider()

    private let privacyButton = UIButton(type: .system)
    /// IPが米国、または地域判定がまだ済んでいない(不明)場合のみ true。
    /// この端末が対象になる場合だけ「同意設定を管理」の項目を出す。
    private let showsPrivacyRow = ConsentManager.shared.shouldShowUSPrivacyOption

    /// 音量・同意設定・ほかのアプリをまとめて載せる。画面が低いとき(横向きなど)はスクロールする。
    private let scrollView = UIScrollView()
    private let otherAppsLabel = UILabel()
    private var otherAppButtons: [UIButton] = []

    /// プライバシーポリシー(Web のページを開く)。審査ガイドライン 5.1.1 で、アプリの中からも見られるようにする。
    private let policyButton = UIButton(type: .system)
    static let privacyPolicyURL = URL(string: "https://eik-awa.github.io/privacy_policy/")!

    private let closeButton = UIButton(type: .system)

    var onClose: (() -> Void)?
    /// ほかのアプリのページを開く(テストや呼び出し元で差し替えられるように)。
    var openURL: (URL) -> Void = { UIApplication.shared.open($0) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        let cream = UIColor(red: 1, green: 248/255, blue: 236/255, alpha: 1)
        let accent = UIColor(red: 1, green: 233/255, blue: 184/255, alpha: 1)

        dim.backgroundColor = UIColor(white: 0, alpha: 0.55)
        dim.frame = bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(dim)
        let tap = UITapGestureRecognizer(target: self, action: #selector(dimTapped))
        dim.addGestureRecognizer(tap)

        card.backgroundColor = UIColor(red: 27/255, green: 34/255, blue: 71/255, alpha: 0.98)
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1
        card.layer.borderColor = cream.withAlphaComponent(0.18).cgColor
        addSubview(card)

        titleLabel.text = "設定"
        titleLabel.textColor = cream
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textAlignment = .center
        card.addSubview(titleLabel)

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.indicatorStyle = .white
        scrollView.alwaysBounceVertical = false
        scrollView.delaysContentTouches = false
        card.addSubview(scrollView)

        configureRow(label: bgmLabel, value: bgmValueLabel, slider: bgmSlider,
                     title: "BGM 音量",
                     initialValue: AudioManager.shared.bgmVolume,
                     action: #selector(bgmChanged),
                     cream: cream, accent: accent)

        configureRow(label: seLabel, value: seValueLabel, slider: seSlider,
                     title: "効果音 音量",
                     initialValue: AudioManager.shared.seVolume,
                     action: #selector(seChanged),
                     cream: cream, accent: accent)

        if showsPrivacyRow {
            privacyButton.setTitle("同意設定を管理", for: .normal)
            privacyButton.setTitleColor(cream, for: .normal)
            privacyButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
            privacyButton.layer.cornerRadius = 10
            privacyButton.layer.borderWidth = 1
            privacyButton.layer.borderColor = cream.withAlphaComponent(0.4).cgColor
            privacyButton.addTarget(self, action: #selector(privacyTapped), for: .touchUpInside)
            scrollView.addSubview(privacyButton)
        }

        otherAppsLabel.text = "ほかのアプリ"
        otherAppsLabel.textColor = cream.withAlphaComponent(0.85)
        otherAppsLabel.font = .systemFont(ofSize: 13, weight: .medium)
        scrollView.addSubview(otherAppsLabel)

        for (i, app) in OtherApp.all.enumerated() {
            let b = UIButton(type: .custom)
            b.tag = i
            b.accessibilityIdentifier = "other-app-\(app.slug)"
            b.accessibilityLabel = "\(app.name)(\(app.genre))。App Store で開く"
            let title = NSMutableAttributedString(
                string: app.name,
                attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: cream])
            title.append(NSAttributedString(
                string: "  \(app.genre)\n",
                attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: accent]))
            title.append(NSAttributedString(
                string: app.catchCopy,
                attributes: [.font: UIFont.systemFont(ofSize: 12, weight: .regular), .foregroundColor: cream.withAlphaComponent(0.75)]))
            let text = UILabel()
            text.attributedText = title
            text.numberOfLines = 2
            text.lineBreakMode = .byTruncatingTail
            text.adjustsFontSizeToFitWidth = true
            text.minimumScaleFactor = 0.8
            text.isUserInteractionEnabled = false
            text.tag = 998
            b.addSubview(text)
            b.backgroundColor = cream.withAlphaComponent(0.06)
            b.layer.cornerRadius = 10
            b.layer.borderWidth = 1
            b.layer.borderColor = cream.withAlphaComponent(0.25).cgColor
            let chevron = UILabel()
            chevron.text = "›"
            chevron.textColor = cream.withAlphaComponent(0.6)
            chevron.font = .systemFont(ofSize: 20, weight: .regular)
            chevron.tag = 999
            chevron.isUserInteractionEnabled = false
            b.addSubview(chevron)
            b.addTarget(self, action: #selector(otherAppTapped(_:)), for: .touchUpInside)
            scrollView.addSubview(b)
            otherAppButtons.append(b)
        }

        policyButton.setTitle("プライバシーポリシー", for: .normal)
        policyButton.setTitleColor(cream.withAlphaComponent(0.85), for: .normal)
        policyButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        policyButton.accessibilityIdentifier = "privacy-policy"
        policyButton.accessibilityHint = "Safari でプライバシーポリシーのページを開きます"
        policyButton.layer.cornerRadius = 10
        policyButton.layer.borderWidth = 1
        policyButton.layer.borderColor = cream.withAlphaComponent(0.25).cgColor
        policyButton.addTarget(self, action: #selector(policyTapped), for: .touchUpInside)
        scrollView.addSubview(policyButton)

        closeButton.setTitle("閉じる", for: .normal)
        closeButton.setTitleColor(cream, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        closeButton.layer.cornerRadius = 10
        closeButton.layer.borderWidth = 1
        closeButton.layer.borderColor = cream.withAlphaComponent(0.4).cgColor
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        card.addSubview(closeButton)

        updateBgmValue()
        updateSeValue()
    }

    private func configureRow(label: UILabel, value: UILabel, slider: UISlider,
                              title: String, initialValue: Float, action: Selector,
                              cream: UIColor, accent: UIColor) {
        label.text = title
        label.textColor = cream.withAlphaComponent(0.85)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        scrollView.addSubview(label)

        value.textColor = cream.withAlphaComponent(0.7)
        value.font = .systemFont(ofSize: 13, weight: .regular)
        value.textAlignment = .right
        scrollView.addSubview(value)

        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.value = initialValue
        slider.minimumTrackTintColor = accent
        slider.maximumTrackTintColor = cream.withAlphaComponent(0.2)
        slider.thumbTintColor = cream
        slider.addTarget(self, action: action, for: .valueChanged)
        scrollView.addSubview(slider)
    }

    /// ほかのアプリの1行の高さと間隔
    private static let otherAppRowH: CGFloat = 52
    private static let otherAppGap: CGFloat = 8

    override func layoutSubviews() {
        super.layoutSubviews()
        let w: CGFloat = min(bounds.width - 48, 320)
        let inner = w - 48

        // スクロールする中身の座標(scrollView の中)。以前の並び(音量 → 同意設定)はそのまま。
        bgmLabel.frame      = CGRect(x: 24, y: 0, width: 160, height: 20)
        bgmValueLabel.frame = CGRect(x: w - 24 - 60, y: 0, width: 60, height: 20)
        bgmSlider.frame     = CGRect(x: 24, y: 26, width: inner, height: 30)

        seLabel.frame       = CGRect(x: 24, y: 74, width: 160, height: 20)
        seValueLabel.frame  = CGRect(x: w - 24 - 60, y: 74, width: 60, height: 20)
        seSlider.frame      = CGRect(x: 24, y: 100, width: inner, height: 30)

        var y: CGFloat = 142
        if showsPrivacyRow {
            privacyButton.frame = CGRect(x: 24, y: y, width: inner, height: 40)
            y += 56
        }

        y += 6
        otherAppsLabel.frame = CGRect(x: 24, y: y, width: inner, height: 20)
        y += 26
        for b in otherAppButtons {
            b.frame = CGRect(x: 24, y: y, width: inner, height: Self.otherAppRowH)
            b.viewWithTag(998)?.frame = CGRect(x: 12, y: 4, width: inner - 40, height: Self.otherAppRowH - 8)
            if let chevron = b.viewWithTag(999) {
                chevron.frame = CGRect(x: inner - 22, y: 0, width: 14, height: Self.otherAppRowH)
            }
            y += Self.otherAppRowH + Self.otherAppGap
        }
        y += 6
        policyButton.frame = CGRect(x: 24, y: y, width: inner, height: 36)
        y += 36 + Self.otherAppGap
        let contentH = y - Self.otherAppGap + 4

        // カード: タイトル(70) + 中身 + 閉じる(76)。画面に収まらないときは中身をスクロールさせる。
        let headerH: CGFloat = 70
        let footerH: CGFloat = 76
        let maxH = bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - 24
        let h = min(headerH + contentH + footerH, max(maxH, headerH + footerH + 60))
        let top = safeAreaInsets.top + (bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - h) / 2
        card.frame = CGRect(x: (bounds.width - w) / 2, y: top, width: w, height: h)
        titleLabel.frame = CGRect(x: 0, y: 20, width: w, height: 30)
        scrollView.frame = CGRect(x: 0, y: headerH, width: w, height: h - headerH - footerH)
        scrollView.contentSize = CGSize(width: w, height: contentH)

        closeButton.frame   = CGRect(x: 24, y: h - 60, width: inner, height: 44)
    }

    @objc private func bgmChanged() {
        AudioManager.shared.bgmVolume = bgmSlider.value
        updateBgmValue()
    }

    @objc private func seChanged() {
        AudioManager.shared.seVolume = seSlider.value
        updateSeValue()
        AudioManager.shared.playSE("se_good")
    }

    @objc private func closeTapped() { onClose?() }
    @objc private func dimTapped() { onClose?() }
    @objc private func privacyTapped() { ConsentManager.shared.reopenConsentUI() }
    @objc private func policyTapped() { openURL(Self.privacyPolicyURL) }

    @objc private func otherAppTapped(_ sender: UIButton) {
        guard OtherApp.all.indices.contains(sender.tag) else { return }
        let app = OtherApp.all[sender.tag]
        Analytics.logEvent("other_app_open", parameters: ["app": app.slug, "from": "settings"])
        openURL(app.appStoreURL)
    }

    private func updateBgmValue() {
        bgmValueLabel.text = "\(Int(bgmSlider.value * 100))"
    }

    private func updateSeValue() {
        seValueLabel.text = "\(Int(seSlider.value * 100))"
    }
}
