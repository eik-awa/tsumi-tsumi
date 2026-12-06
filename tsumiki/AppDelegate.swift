import FirebaseAnalytics
import FirebaseCore
import IronSource
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        FirebaseApp.configure()
        // 同意の応答が済むまでは収集を止めておき、同意前収集を避ける。
        Analytics.setAnalyticsCollectionEnabled(false)
        print("[DebugBadge] Identifier: \(DebugDeviceConfig.persistentDeviceID)")

        AudioManager.shared.startBGM()

        // GDPR/CCPA同意(InMobi Choice)は毎回起動時に確認する。EEA/UK/米国州法の対象外
        // ユーザーには同意UIを表示せず即座に解決するので、この呼び出し自体は軽量。
        // ★重要: 広告SDKの起動はこのコールバックの中に入れない。CMPがオフライン等で
        // ハングした場合(同意UI表示中はタイムアウト保護が効かない仕様のため)、
        // それに広告起動を連動させていると全ユーザーで広告が出なくなる事故につながる
        // (実際に別アプリでこれが原因で広告収益がゼロになった前例がある)。
        // LevelPlay SDK は同意結果(IAB TCF文字列)を UserDefaults から都度自動で読み取るため、
        // 同意が未解決のまま広告SDKを起動しても安全(GDPR対象地域では制限がかかった状態で
        // 配信され、対象外地域では通常どおり配信される)。ここでは Analytics の有効化にのみ使う。
        ConsentManager.shared.requestConsentIfNeeded { resolved in
            DispatchQueue.main.async {
                if resolved && ConsentManager.shared.canEnableAnalytics {
                    Analytics.setAnalyticsCollectionEnabled(true)
                } else if !resolved {
                    print("[Consent] resolution timed out (offline?) — keeping analytics collection disabled")
                } else {
                    print("[Consent] analytics purpose consent denied — keeping analytics collection disabled")
                }
            }
        }

        // 積み積みは子ども向けではない(13歳未満を対象としない)。同意の解決有無とは無関係に設定できる。
        LPMPrivacySettings.setCOPPA(false)

        // ATT が未決定な初回セッションでは、広告SDKの初期化(＝ATTダイアログ)を
        // 起動直後ではなく初回プレイを終えた直後まで遅らせる(GameViewController 側で実施)。
        // 既に許諾済み/拒否済みの端末はここで通常どおりすぐに開始する。同意フローの結果を待たない。
        if !AdsManager.shared.shouldDeferAdsUntilFirstPlayEnds {
            AdsManager.shared.start()
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
    }
}
