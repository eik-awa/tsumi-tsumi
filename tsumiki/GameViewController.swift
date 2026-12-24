import FirebaseAnalytics
import LinkPresentation
import StoreKit
import UIKit

private let GAME_COUNT_KEY = "tsumiki.gameCount"
private let BEST_UPDATE_COUNT_KEY = "tsumiki.bestUpdateCount"

class GameViewController: UIViewController {

    private var gameView: GameView!
    private var bannerContainer: UIView!
    private var bannerView: UIView?
    private var hasOfferedTrackingPrimer = false

    override func loadView() {
        gameView = GameView()
        view = gameView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        gameView.delegate = self

        bannerContainer = UIView()
        bannerContainer.backgroundColor = .clear
        bannerContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bannerContainer)

        NSLayoutConstraint.activate([
            bannerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bannerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bannerContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            bannerContainer.heightAnchor.constraint(equalToConstant: 50)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installBannerIfNeeded()
    }

    /// デバッグ端末では、本番の広告リクエストを送らずプレースホルダーを表示する。
    /// ATT が未決定な初回セッションでは、初回プレイを終えるまでバナー(＝SDK初期化)を待つ。
    private func installBannerIfNeeded() {
        guard bannerView == nil else { return }

        if DebugDeviceConfig.isDebugDevice {
            let placeholder = DebugAdPlaceholderView()
            placeholder.hostViewController = self
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            bannerContainer.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.leadingAnchor.constraint(equalTo: bannerContainer.leadingAnchor),
                placeholder.trailingAnchor.constraint(equalTo: bannerContainer.trailingAnchor),
                placeholder.topAnchor.constraint(equalTo: bannerContainer.topAnchor),
                placeholder.bottomAnchor.constraint(equalTo: bannerContainer.bottomAnchor)
            ])
            bannerView = placeholder
            return
        }

        guard !AdsManager.shared.shouldDeferAdsUntilFirstPlayEnds else { return }

        AdsManager.shared.start { [weak self] in
            guard let self, self.bannerView == nil else { return }
            let banner = AdsManager.shared.makeBanner(rootViewController: self)
            banner.translatesAutoresizingMaskIntoConstraints = false
            self.bannerContainer.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.leadingAnchor.constraint(equalTo: self.bannerContainer.leadingAnchor),
                banner.trailingAnchor.constraint(equalTo: self.bannerContainer.trailingAnchor),
                banner.topAnchor.constraint(equalTo: self.bannerContainer.topAnchor),
                banner.bottomAnchor.constraint(equalTo: self.bannerContainer.bottomAnchor)
            ])
            self.bannerView = banner
        }
    }

    override var prefersStatusBarHidden: Bool { true }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? .allButUpsideDown : .all
    }
}

// MARK: - GameViewDelegate

extension GameViewController: GameViewDelegate {

    func gameViewDidRequestSettings() {
        gameView.isInputBlocked = true
        let overlay = SettingsOverlay(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onClose = { [weak self, weak overlay] in
            overlay?.removeFromSuperview()
            self?.gameView.isInputBlocked = false
        }
        view.addSubview(overlay)
    }

    func gameViewDidRequestShare(score: Int, image: UIImage?) {
        let text = """
        「積み積み」で \(score) 段まで積めた！
        https://apps.apple.com/gm/app/積み積み/id6779612241
        """
        // プレビュー（共有シート上部のアイコン横）に見出しを出す。
        let previewTitle = "「積み積み」で \(score) 段まで積めた！"
        var items: [Any] = [ShareTextSource(text: text, previewTitle: previewTitle, previewImage: image)]
        if let image = image {
            items.append(image)
        }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = activity.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        present(activity, animated: true)
    }

    func gameViewDidRequestMainMenu(score: Int, completion: @escaping () -> Void) {
        completion()
    }

    func gameViewDidRequestContinue(completion: @escaping (Bool) -> Void) {
        AdsManager.shared.showRewarded(from: self, completion: completion)
    }

    func gameViewDidRequestBlockThemes() {
        gameView.isInputBlocked = true
        Analytics.logEvent("theme_open", parameters: nil)
        let overlay = BlockThemeOverlay(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onClose = { [weak self, weak overlay] in
            overlay?.removeFromSuperview()
            self?.gameView.isInputBlocked = false
        }
        overlay.onSelect = { [weak self] theme in
            Analytics.logEvent("theme_select", parameters: ["theme": theme.id])
            self?.gameView.reloadBlockTheme()
        }
        overlay.onUnlockRequest = { [weak self] theme, completion in
            guard let self else { completion(false); return }
            Analytics.logEvent("theme_video_tap", parameters: ["theme": theme.id])
            AdsManager.shared.showRewarded(from: self, context: "theme") { success in
                DispatchQueue.main.async {
                    if success {
                        // 報酬広告の点検(視聴完了と付与の突き合わせ)で「続きから」と同じに数えられるように。
                        Analytics.logEvent("reward_granted", parameters: ["context": "theme"])
                        Analytics.logEvent("theme_unlock", parameters: ["theme": theme.id])
                    } else {
                        Analytics.logEvent("theme_video_fail", parameters: ["theme": theme.id])
                    }
                    completion(success)
                }
            }
        }
        view.addSubview(overlay)
    }

    func gameViewDidRequestRanking(score: Int?) {
        gameView.isInputBlocked = true
        let overlay = RankingOverlay(frame: view.bounds, score: score)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onClose = { [weak self, weak overlay] in
            overlay?.removeFromSuperview()
            self?.gameView.isInputBlocked = false
        }
        view.addSubview(overlay)
    }

    func gameViewDidEndGame(score: Int, usedContinue: Bool) {
        let count = UserDefaults.standard.integer(forKey: GAME_COUNT_KEY) + 1
        UserDefaults.standard.set(count, forKey: GAME_COUNT_KEY)

        // ATT が未決定なら、初回プレイを終えたこのタイミングで許諾フローを始める
        // (起動直後ではなく、システムダイアログの前に簡単な説明を挟む)。
        offerTrackingPrimerIfNeeded()

        // リワード広告を見た直後(続きから使用)のゲーム終了ではインステを出さない。
        if !usedContinue, AdsManager.shared.shouldShowInterstitial(playCount: count) {
            AdsManager.shared.showInterstitialIfReady(from: self)
        }
    }

    /// ゲームオーバーとは独立して、自己ベストを更新した瞬間に呼ばれる。
    /// 「負けた直後」より星がつきやすいタイミングでレビューを促す。
    func gameViewDidUpdateBestScore(_ best: Int) {
        let count = UserDefaults.standard.integer(forKey: BEST_UPDATE_COUNT_KEY) + 1
        UserDefaults.standard.set(count, forKey: BEST_UPDATE_COUNT_KEY)
        // 3・10・30 回目の自己ベスト更新でレビューを促す（Apple が年 3 回まで自動制限）
        guard [3, 10, 30].contains(count) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let scene = self?.view.window?.windowScene else { return }
            SKStoreReviewController.requestReview(in: scene)
        }
    }

    /// 初回プレイを終えたこのタイミングで、ATT許諾 → 広告SDK初期化、の順に進める。
    /// GDPR/CCPA同意(InMobi Choice)は起動時に AppDelegate 側で毎回確認済みなので、
    /// ここでは ATT の順序(起動直後ではなく初回プレイ後)だけを担当する。
    private func offerTrackingPrimerIfNeeded() {
        guard AdsManager.shared.shouldDeferAdsUntilFirstPlayEnds, !hasOfferedTrackingPrimer else { return }
        hasOfferedTrackingPrimer = true
        presentTrackingPrimerAlert()
    }

    /// システムのATTダイアログの前に、簡単な説明を挟む(許諾率を上げるための「プリパーミッション」)。
    /// 「今はしない」を選んだ場合はこのセッション中は再度出さず、広告は次回起動以降にお預けにする。
    private func presentTrackingPrimerAlert() {
        let alert = UIAlertController(
            title: "広告を最適化しますか？",
            message: "トラッキングを許可すると、広告が最適化されて、このゲームを無料で続けられます。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "許可する", style: .default) { [weak self] _ in
            AdsManager.shared.requestTrackingThenStart {
                DispatchQueue.main.async { self?.installBannerIfNeeded() }
            }
        })
        alert.addAction(UIAlertAction(title: "今はしない", style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - Share Item Source

/// Provides share text for messaging activities, but omits it for image-only
/// activities like "Save Image" so the user just gets a clean screenshot.
/// Also supplies LPLinkMetadata so the share sheet's top preview shows a title
/// (and the result image) next to the app icon instead of an icon alone.
private final class ShareTextSource: NSObject, UIActivityItemSource {

    private let text: String
    private let previewTitle: String
    private let previewImage: UIImage?

    init(text: String, previewTitle: String, previewImage: UIImage?) {
        self.text = text
        self.previewTitle = previewTitle
        self.previewImage = previewImage
        super.init()
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        text
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        switch activityType {
        case .saveToCameraRoll, .assignToContact, .print, .copyToPasteboard:
            return nil
        default:
            // "Save to Files" has no public constant; match by raw value so the
            // share sheet only writes the image, not a separate text file.
            if let raw = activityType?.rawValue,
               raw.contains("SaveToFiles") || raw.contains("CloudDocsUI") {
                return nil
            }
            return text
        }
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = previewTitle
        metadata.originalURL = URL(string: "積み積み")
        if let image = previewImage {
            metadata.imageProvider = NSItemProvider(object: image)
            metadata.iconProvider = NSItemProvider(object: image)
        }
        return metadata
    }
}

// MARK: - Debug Ad Placeholder

/// デバッグ端末用のプレースホルダー。バナー領域自体をタップすると LevelPlay の Test Suite が起動する。
private final class DebugAdPlaceholderView: UIView {

    weak var hostViewController: UIViewController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.18, alpha: 1)

        let label = UILabel()
        label.text = "テストモード"
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = UIColor(white: 0.55, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleTap() {
        guard let hostViewController else { return }
        AdsManager.shared.launchTestSuite(from: hostViewController)
    }
}
