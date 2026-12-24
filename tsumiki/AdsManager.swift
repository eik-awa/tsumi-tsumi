import UIKit
import AppTrackingTransparency
import IronSource
import FirebaseAnalytics

final class AdsManager: NSObject {

    static let shared = AdsManager()

    private let appKey = "27a7c3f75"
    let bannerAdUnitID   = "7lke5bc7kby2v4mc"
    // TODO: LevelPlay ダッシュボードの実際のリワード Ad Unit ID に差し替える
    let rewardedAdUnitID = "z8e5t2halyz5pncg"
    // TODO: LevelPlay ダッシュボードの実際のインタースティシャル Ad Unit ID に差し替える
    let interstitialAdUnitID = "urwr2u96895sfq35"

    private(set) var isInitialized = false
    private var completions: [() -> Void] = []

    private enum InitState { case idle, initializing, ready, failed }
    private var initState: InitState = .idle
    private var initRetryCount = 0
    private var initRetryWorkItem: DispatchWorkItem?
    /// バックオフ待機・初期化リトライはフォアグラウンドでのみ動作させる。
    private var isForeground = true

    // MARK: - Rewarded Ad

    private var rewardedAd: LPMRewardedAd?
    private var rewardedOnResult: ((Bool) -> Void)?
    /// 表示中の広告の強参照と、今回の視聴で didRewardAd が届いたか。
    /// didRewardAd は didCloseAd より後に届くことがある(LevelPlay の公式ドキュメントに明記)。
    /// 以前は閉じた瞬間に失敗(false)で確定し、さらに次の広告で差し替えて表示中の広告を手放して
    /// いたため、最後まで見たのにコンティニューできないことがありえた。
    private var showingRewardedAd: LPMRewardedAd?
    private var rewardGranted = false
    /// 今出しているリワード広告がどのボタンからか(計測の context)。「続きから」か「ブロックの色」。
    private var rewardedContext = "continue"
    private var rewardedPending: ((Bool) -> Void)?
    /// ロード開始時刻。`didLoadAd` / `didFailToLoadAd` で nil に戻す。
    /// 45秒経過してもどちらのコールバックも返らない場合(広告ブロックによるパケット破棄など)は
    /// スタックとみなし、ロード中扱いを解除して再ロードを許可する。
    private var rewardedLoadStartedAt: Date?
    private var rewardedIsLoading: Bool {
        guard let t = rewardedLoadStartedAt else { return false }
        return Date().timeIntervalSince(t) <= 45
    }
    /// show() リクエストごとに採番する連番。タイムアウトを「そのリクエスト」に紐づける
    /// (連続呼び出し時に古いタイムアウトが新しいリクエストを誤ってキャンセルしないようにする)。
    private var rewardedRequestSeq: UInt64 = 0
    private var rewardedPendingRequestID: UInt64?

    // MARK: - Interstitial Ad

    private var interstitialAd: LPMInterstitialAd?
    private lazy var interstitialDelegateProxy: InterstitialDelegateProxy = {
        let proxy = InterstitialDelegateProxy()
        proxy.manager = self
        return proxy
    }()
    private var interstitialLoadStartedAt: Date?
    private var interstitialIsLoading: Bool {
        guard let t = interstitialLoadStartedAt else { return false }
        return Date().timeIntervalSince(t) <= 45
    }
    private var lastInterstitialShownAt: Date?
    private let interstitialMinInterval: TimeInterval = 300
    private let interstitialFreeSessions = 5
    private let interstitialEveryNPlays = 5

    // MARK: - ATT

    private var hasStartedAdsLifecycle = false

    private override init() {
        super.init()
        // バックグラウンドに入ったら初期化リトライを止め、次のフォアグラウンド復帰まで待つ。
        // 復帰時は失敗していれば即リトライ、成功済みなら手持ちの広告を必要に応じて再ロードする
        // (広告ブロックの解除など、バックグラウンド中の状況変化から復旧できるようにする)。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func handleDidEnterBackground() {
        isForeground = false
        initRetryWorkItem?.cancel()
        initRetryWorkItem = nil
    }

    @objc private func handleWillEnterForeground() {
        isForeground = true
        switch initState {
        case .failed:
            initRetryWorkItem?.cancel()
            initRetryWorkItem = nil
            beginInitIfNeeded()
        case .ready:
            preloadRewarded()
            preloadInterstitial()
        case .idle, .initializing:
            break
        }
    }

    /// ATT が未決定(初回セッションでまだシステムダイアログを出していない)かどうか。
    /// これが true の間は、初回プレイを終えるまで SDK 初期化(＝広告)を遅らせる。
    var shouldDeferAdsUntilFirstPlayEnds: Bool {
        if #available(iOS 14, *) {
            return ATTrackingManager.trackingAuthorizationStatus == .notDetermined
        }
        return false
    }

    /// ATT の許諾結果(コールバック完了)を待ってから SDK を初期化する。
    /// 既に許諾済み/拒否済みの場合はシステムダイアログが出ないため、通常の start() と同じ。
    func requestTrackingThenStart(completion: (() -> Void)? = nil) {
        guard !hasStartedAdsLifecycle else {
            start(completion: completion)
            return
        }
        hasStartedAdsLifecycle = true
        if #available(iOS 14, *) {
            ATTrackingManager.requestTrackingAuthorization { [weak self] _ in
                DispatchQueue.main.async { self?.start(completion: completion) }
            }
        } else {
            start(completion: completion)
        }
    }

    func start(completion: (() -> Void)? = nil) {
        if let completion {
            if isInitialized {
                completion()
            } else {
                completions.append(completion)
            }
        }
        beginInitIfNeeded()
    }

    /// 未初期化ならバックオフ待ちをスキップして即時リトライする。
    private func beginInitIfNeeded() {
        guard initState == .idle || initState == .failed else { return }

        #if targetEnvironment(simulator)
        print("[AdsManager] simulator: skipping SDK init")
        return
        #else
        initState = .initializing

        if DebugDeviceConfig.isDebugDevice {
            LevelPlay.setMetaDataWithKey("is_test_suite", value: "enable")
            // デバッグ端末のみ Xcode コンソールに詳細ログを出す。
            // 初期化時に各アダプター(UnityAdsAdapter 等)が読み込まれたかどうかを
            // "IronSource - ... Adapter" のようなログで目視確認できる。
            ISLoggerManager.sharedInstance().setLoggingLevels(0, publisher: 0, console: 1)
        }
        // GDPR/CCPA同意は ConsentManager(InMobi Choice)が起動時に収集し、IAB TCF文字列として
        // UserDefaults に保存する。LevelPlay SDK はそれを初期化時に自動で読み取るため、
        // ここで個別に LPMPrivacySettings へ渡す必要はない。

        let request = LPMInitRequestBuilder(appKey: appKey).build()
        LevelPlay.initWith(request) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    print("[AdsManager] init failed: \(error)")
                    self.initState = .failed
                    self.scheduleInitRetry()
                    return
                }
                self.initState = .ready
                self.initRetryCount = 0
                self.initRetryWorkItem?.cancel()
                self.initRetryWorkItem = nil
                self.isInitialized = true
                self.completions.forEach { $0() }
                self.completions.removeAll()
                self.preloadRewarded()
                self.preloadInterstitial()
                // デバッグ端末でのみ、アダプター(Unity Ads等)が正しく統合されているかを
                // コンソールに出力する(本番端末では余計なログを出さないよう限定)。
                if DebugDeviceConfig.isDebugDevice {
                    LevelPlay.validateIntegration()
                }
            }
        }
        #endif
    }

    /// 初期化失敗時、指数バックオフで再試行する(5→15→30→60秒、以降60秒固定)。
    /// 上限回数は設けない。フォアグラウンドにいる間だけ動作する。
    private func scheduleInitRetry() {
        guard isForeground else { return }
        let delays: [TimeInterval] = [5, 15, 30, 60]
        let delay = delays[min(initRetryCount, delays.count - 1)]
        initRetryCount += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.initState == .failed else { return }
            self.beginInitIfNeeded()
        }
        initRetryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Banner

    func makeBanner(rootViewController: UIViewController) -> UIView {
        let config = LPMBannerAdViewConfigBuilder()
            .set(adSize: .banner())
            .build()
        let banner = LPMBannerAdView(adUnitId: bannerAdUnitID, config: config)
        banner.loadAd(with: rootViewController)
        return banner
    }

    // MARK: - Rewarded

    var isRewardedReady: Bool {
        rewardedAd?.isAdReady() == true
    }

    private func preloadRewarded() {
        guard !rewardedIsLoading else { return }
        rewardedLoadStartedAt = Date()
        let ad = LPMRewardedAd(adUnitId: rewardedAdUnitID)
        ad.setDelegate(self)
        rewardedAd = ad
        ad.loadAd()
    }

    /// 広告を表示する。視聴完了で true、未ロード/失敗/途中離脱で false をコールバック。
    /// デバッグ端末では本番広告を消費せず、モーダルで 3 秒待って成功を返す。
    func showRewarded(from viewController: UIViewController, context: String = "continue", completion: @escaping (Bool) -> Void) {
        rewardedContext = context
        if DebugDeviceConfig.isDebugDevice {
            let alert = UIAlertController(
                title: "テスト広告",
                message: "デバッグ端末のため疑似広告です…",
                preferredStyle: .alert)
            viewController.present(alert, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                alert.dismiss(animated: true) { completion(true) }
            }
            return
        }

        if let ad = rewardedAd, ad.isAdReady() {
            rewardedOnResult = completion
            rewardedPendingRequestID = nil
            beginShowingRewarded(ad)
            ad.showAd(viewController: viewController, placementName: nil)
            return
        }
        // ロード中または未ロードなら最大 10 秒待つ。リクエストIDを採番し、
        // 自分より後のリクエストが既に処理されていたらこのタイムアウトは何もしない。
        rewardedRequestSeq += 1
        let myID = rewardedRequestSeq
        rewardedPendingRequestID = myID
        rewardedPending = completion
        preloadRewarded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.rewardedPendingRequestID == myID else { return }
            self.rewardedPendingRequestID = nil
            let cb = self.rewardedPending
            self.rewardedPending = nil
            cb?(false)
        }
    }

    private func finishRewarded(_ success: Bool) {
        guard let cb = rewardedOnResult else { return }
        rewardedOnResult = nil
        cb(success)
    }

    private func beginShowingRewarded(_ ad: LPMRewardedAd) {
        showingRewardedAd = ad
        rewardGranted = false
    }

    // MARK: - Interstitial

    private func preloadInterstitial() {
        guard !interstitialIsLoading else { return }
        interstitialLoadStartedAt = Date()
        let ad = LPMInterstitialAd(adUnitId: interstitialAdUnitID)
        ad.setDelegate(interstitialDelegateProxy)
        interstitialAd = ad
        ad.loadAd()
    }

    /// ゲームオーバー回数をもとに、インタースティシャルを見せてよいタイミングか判定する。
    /// 最初の数プレイは免除し、以降は一定間隔ごと・前回表示から一定時間以上空けてから出す。
    /// デバッグ端末でもこの頻度判定自体は行う(テスト広告で体感確認できるように)。
    func shouldShowInterstitial(playCount: Int) -> Bool {
        guard playCount > interstitialFreeSessions else { return false }
        guard (playCount - interstitialFreeSessions) % interstitialEveryNPlays == 0 else { return false }
        if let last = lastInterstitialShownAt, Date().timeIntervalSince(last) < interstitialMinInterval {
            return false
        }
        return true
    }

    /// 準備できていれば表示する。まだなら次回に備えてロードだけ進めておく。
    /// デバッグ端末では本番広告を消費せず、モーダルで 3 秒待つ疑似広告にする(リワードと同じ扱い)。
    func showInterstitialIfReady(from viewController: UIViewController) {
        if DebugDeviceConfig.isDebugDevice {
            lastInterstitialShownAt = Date()
            let alert = UIAlertController(
                title: "テスト広告",
                message: "デバッグ端末のため疑似インタースティシャルです…",
                preferredStyle: .alert)
            viewController.present(alert, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                alert.dismiss(animated: true)
            }
            return
        }

        guard let ad = interstitialAd, ad.isAdReady() else {
            preloadInterstitial()
            return
        }
        lastInterstitialShownAt = Date()
        ad.showAd(viewController: viewController, placementName: nil)
    }

    fileprivate func interstitialDidLoad() {
        interstitialLoadStartedAt = nil
    }

    fileprivate func interstitialDidFailToLoad() {
        interstitialLoadStartedAt = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.preloadInterstitial() }
    }

    fileprivate func interstitialDidClose() {
        preloadInterstitial()
    }

    // MARK: - Test Suite

    func launchTestSuite(from viewController: UIViewController) {
        guard isInitialized else { return }
        LevelPlay.launchTestSuite(viewController)
    }
}

// MARK: - LPMRewardedAdDelegate

extension AdsManager: LPMRewardedAdDelegate {

    func didLoadAd(with adInfo: LPMAdInfo) {
        print("[AdsManager] rewarded loaded")
        rewardedLoadStartedAt = nil
        if let cb = rewardedPending,
           let ad = rewardedAd, ad.isAdReady(),
           let vc = UIApplication.shared.tsRootViewController {
            rewardedPending = nil
            rewardedPendingRequestID = nil
            rewardedOnResult = cb
            beginShowingRewarded(ad)
            ad.showAd(viewController: vc, placementName: nil)
        }
    }

    func didFailToLoadAd(withAdUnitId adUnitId: String, error: Error) {
        print("[AdsManager] rewarded load failed: \(error)")
        rewardedLoadStartedAt = nil
        if let cb = rewardedPending {
            rewardedPending = nil
            rewardedPendingRequestID = nil
            cb(false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.preloadRewarded() }
    }

    func didDisplayAd(with adInfo: LPMAdInfo) {}
    func didClickAd(with adInfo: LPMAdInfo) {}

    func didRewardAd(with adInfo: LPMAdInfo, reward: LPMReward) {
        // 広告SDKが視聴完了を返した回数。ゲーム側の reward_granted と突き合わせ、
        // 見たのにコンティニューできていないことをレポートで検知する。
        Analytics.logEvent("reward_ad_completed", parameters: ["context": rewardedContext])
        rewardGranted = true
        if rewardedOnResult == nil {
            Analytics.logEvent("reward_lost", parameters: ["context": rewardedContext, "reason": "not_pending"])
        }
        finishRewarded(true)
    }

    func didFailToDisplayAd(with adInfo: LPMAdInfo, error: Error) {
        print("[AdsManager] rewarded display failed: \(error)")
        showingRewardedAd = nil
        finishRewarded(false)
    }

    func didCloseAd(with adInfo: LPMAdInfo) {
        // 視聴完了の通知が閉じた後に届くことがあるので、すぐには失敗で確定させず少し待つ。
        // 表示中の広告への参照も、その間は手放さない。
        preloadRewarded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            if !self.rewardGranted { self.finishRewarded(false) }
            self.showingRewardedAd = nil
        }
    }
}

// MARK: - LPMInterstitialAdDelegate
//
// LPMRewardedAdDelegate と LPMInterstitialAdDelegate は Swift 上の関数シグネチャが
// 同名(didLoadAd(with:) 等)になるため、AdsManager 自身には2つ目の適合をせず、
// 専用のプロキシに委譲する。

private final class InterstitialDelegateProxy: NSObject, LPMInterstitialAdDelegate {
    weak var manager: AdsManager?

    func didLoadAd(with adInfo: LPMAdInfo) {
        manager?.interstitialDidLoad()
    }

    func didFailToLoadAd(withAdUnitId adUnitId: String, error: Error) {
        print("[AdsManager] interstitial load failed: \(error)")
        manager?.interstitialDidFailToLoad()
    }

    func didDisplayAd(with adInfo: LPMAdInfo) {}
    func didClickAd(with adInfo: LPMAdInfo) {}

    func didFailToDisplayAd(with adInfo: LPMAdInfo, error: Error) {
        print("[AdsManager] interstitial display failed: \(error)")
    }

    func didCloseAd(with adInfo: LPMAdInfo) {
        manager?.interstitialDidClose()
    }
}

// MARK: - UIApplication helper

private extension UIApplication {
    var tsRootViewController: UIViewController? {
        connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow })?
            .rootViewController
    }
}
