//
//  ConsentManager.swift
//  tsumiki
//
//  GDPR(EEA/UK)・CCPA等(米国州法)向けの同意収集(InMobi Choice CMP)。
//  IAB TCF v2.2 / Google Additional Consent 準拠のため、LevelPlay SDK(7.7.0以降)は
//  ここで集めた GDPR 同意を自動的に読み取ってネットワークへ反映する。
//  CCPA/米国州法については didReceiveUSRegulationsConsent の結果を
//  明示的に LPMPrivacySettings.setCCPA へ渡す。
//
//  事前に https://choice.inmobi.com でアカウント登録し、本アプリの Bundle ID で
//  プロパティを作成して発行される p-code を `pcode` に設定しておく必要がある。
//  未設定/無効なままでも cmpDidError 経由でアプリの起動は止めない。
//
//  ../rogue-like-dungeon の ConsentManager と同じ構成。
//

import Foundation
import UIKit
import StoreKit
import InMobiCMP
import IronSource
import FirebaseAnalytics

final class ConsentManager: NSObject, ChoiceCmpDelegate, CCPADelegate {
    static let shared = ConsentManager()

    /// choice.inmobi.com のアカウントで発行された p-code。プロパティ(Bundle ID)ごとではなく
    /// アカウント単位で共通の値らしく、rogue-like-dungeon と同じ値になる。
    /// eik-awa.tsumi-tsumi は同アカウント配下に別プロパティとして登録済み。
    private let pcode = "e_de1zrrLkmzK"

    private var completion: ((Bool) -> Void)?
    private var didComplete = false
    /// 同意 UI が実際に画面に表示されているかどうか。
    /// 表示中はタイムアウトをスキップし、ユーザーが選択を終えるまで待つ。
    private var consentUIVisible = false

    /// GDPR が適用される場合、TCF Purpose 1(端末への情報保存・アクセス)への同意が
    /// 実際に得られているか。GDPR 非適用地域や、IAB ベンダー同意が一度も届いていない
    /// (=GDPR 対象外と判断された)場合は true のままにしておく。
    /// Firebase Analytics は setAnalyticsCollectionEnabled を呼んだだけでは同意状態を
    /// 見てくれない(TCF 文字列を自動で読む ironSource/LevelPlay とは違う)ため、
    /// ここで明示的にオプトイン同意の有無を反映する。
    private(set) var canEnableAnalytics = true

    private override init() {
        super.init()
    }

    /// アプリ起動時、ATT より前に一度だけ呼ぶ。EEA/UK/米国州法等で同意画面の表示が
    /// 必要な場合はそれが閉じられるまで待ち、不要な場合は即座に completion を呼ぶ。
    /// タイムアウト・エラー時もアプリの起動は止めないが、completion には
    /// 「CMP が実際に応答したか(true)/オフライン等でタイムアウトしたか(false)」を渡す。
    /// false の場合、呼び出し側は Analytics の有効化のみを見送る。広告 SDK の初期化は
    /// 常に実行し、LevelPlay SDK が IAB TCF 文字列を自動読取りして GDPR 制限を適用する。
    func requestConsentIfNeeded(completion: @escaping (Bool) -> Void) {
        self.completion = completion
        self.didComplete = false
        self.consentUIVisible = false

        // この同意画面は EEA/UK・米国向けで、日本では要らない。ところが startChoice を呼ぶと、CMP は
        // 日本と判定していても画面を出す(表示を止める API は無い)。遊ぶ前に長い文面が挟まり、続く
        // トラッキング許可も読まれにくくなるため、日本と分かった端末では CMP を起動しない。
        // 国が分からないとき・日本以外は、今までどおり CMP に任せる。
        // すでに同意・拒否を答えた人は、その選択を保ち、設定から変えられるように CMP を起動する。
        // (ダンジョンローグの ConsentManager と同じ直し)
        guard !hasStoredConsentChoice else {
            startChoice()
            return
        }
        RegionCheck.isJapan { [weak self] isJapan in
            guard let self else { return }
            if isJapan {
                self.finishOnce(resolved: true)
            } else {
                self.startChoice()
            }
        }
    }

    /// この端末で、同意画面に一度でも答えているか(答えると IAB の同意文字列が保存される)。
    private var hasStoredConsentChoice: Bool {
        !(UserDefaults.standard.string(forKey: "IABTCF_TCString") ?? "").isEmpty
    }

    private func startChoice() {
        // ネットワーク不調などで CMP からの応答が一切来ない場合の保険。
        // 同意 UI が画面に表示されている最中(consentUIVisible == true)はタイムアウトをスキップし、
        // ユーザーが選択するまで待つ。
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.consentUIVisible else { return }
            self.finishOnce(resolved: false)
        }

        ChoiceCmp.shared.startChoice(pcode: pcode, delegate: self, ccpaDelegate: self,
                                      shouldDisplayIDFA: false, style: Self.style)
    }

    /// 積み積みの配色(黄昏のクリーム × 紺)に合わせた同意画面のスタイル。ライト/ダーク両方に
    /// 同じ配色を指定し、preferredThemeMode を .dark に固定している。
    private static let style: ChoiceStyle = {
        let colors = ChoiceColor()
        colors.globalBackgroundColor = "#1b2247"
        colors.titleTextColor = "#ffe9b8"
        colors.bodyTextColor = "#fff8ec"
        colors.menuTextColor = "#fff8ec"
        colors.tabBackgroundColor = "#141a38"
        colors.tabTextColor = "#b8bcd6"
        colors.dividerColor = "#2f3766"
        colors.linkTextColor = "#ffe9b8"
        colors.toggleActiveColor = "#ffe9b8"
        colors.toggleInactiveColor = "#4a4f78"
        colors.searchBarBackgroundColor = "#141a38"
        colors.searchBarForegroundColor = "#fff8ec"
        colors.infoButtonForegroundColor = "#ffe9b8"
        colors.buttonBackgroundColor = "#ffe9b8"
        colors.buttonTextColor = "#1b2247"
        colors.buttonDisabledBackgroundColor = "#3a4066"
        colors.buttonDisabledTextColor = "#b8bcd6"
        return ChoiceStyle(preferredThemeMode: .dark, lightModeColors: colors, darkModeColors: colors)
    }()

    /// 設定画面などから、ユーザーが後から同意の選択をやり直せるようにする。
    func reopenConsentUI() {
        ChoiceCmp.shared.forceDisplayUI()
    }

    /// GDPR(EEA/UK)または米国州法(CCPA等)が実際にこの端末のユーザーへ適用されるか。
    /// 日本など対象地域外のユーザーには「同意設定を管理」の項目自体を出す必要がないため、
    /// 設定画面側の表示判定に使う。startChoice が一度も成功していない場合は false を返す。
    var isRegulationApplicable: Bool {
        let info = ChoiceCmp.shared.ping()
        guard info.cmpLoaded else { return false }
        return info.gdprApplies == true || info.usRegulationApplies
    }

    /// 「IPジオロケーションがアメリカ、または地域判定がまだ済んでいない(不明)」場合のみ true。
    /// GDPR(EEA)は対象に含めない — CCPA等アメリカのプライバシー法向けのオプトアウト導線を
    /// どのユーザーに見せるかの判定専用。地域判定がまだ済んでいない間は安全側に倒して表示する。
    var shouldShowUSPrivacyOption: Bool {
        let info = ChoiceCmp.shared.ping()
        guard info.cmpLoaded else { return true }
        return info.usRegulationApplies
    }

    /// 開発用: IAB TCF の同意データを消去して次回起動時に再度同意画面を表示させる。
    func resetConsent() {
        let keys = [
            "IABTCF_TCString", "IABTCF_gdprApplies", "IABTCF_CmpSdkID",
            "IABTCF_CmpSdkVersion", "IABTCF_PolicyVersion", "IABTCF_PurposeConsents",
            "IABTCF_VendorConsents", "IABTCF_VendorLegitimateInterests",
            "IABTCF_PurposeLegitimateInterests", "IABTCF_SpecialFeaturesOptIns",
            "USPrivacy_String", "IABGPP_HDR_GppString"
        ]
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        UserDefaults.standard.synchronize()
        print("[Consent] consent data cleared — relaunch to show consent UI again")
    }

    private func finishOnce(resolved: Bool) {
        guard !didComplete else { return }
        didComplete = true
        let cb = completion
        completion = nil
        DispatchQueue.main.async { cb?(resolved) }
    }

    // MARK: - ChoiceCmpDelegate

    func cmpDidLoad(info: PingResponse) {
        print("[Consent] cmpDidLoad: displayStatus=\(info.displayStatus.rawValue) gdpr=\(info.gdprApplies)")
        if info.displayStatus == .visible {
            // 同意 UI が表示された — ユーザーが選択するまでタイムアウトをブロックする。
            // 米国ユーザーが CCPA opt-out を選択し didReceiveUSRegulationsConsent が呼ばれてから
            // cmpUIStatusChanged(.dismissed) で finishOnce するため、setCCPA が必ず先に完了する。
            consentUIVisible = true
        } else {
            finishOnce(resolved: true)
        }
    }

    func didReceiveIABVendorConsent(gdprData: GDPRData, updated: Bool) {
        print("[Consent] IAB vendor consent updated=\(updated)")
        guard gdprData.gdprApplies ?? false else { return }
        let purpose1Granted = gdprData.purpose.consents["1"] ?? false
        canEnableAnalytics = purpose1Granted
        print("[Consent] GDPR applies — purpose1(device storage/access) granted=\(purpose1Granted)")
        // 設定画面から同意をやり直した場合など、初回起動後の変更もその場で即座に反映する。
        // setAnalyticsCollectionEnabled は同意状態を自動で見てくれないため、明示的に呼ぶ必要がある。
        Analytics.setAnalyticsCollectionEnabled(purpose1Granted)
    }

    func didReceiveNonIABVendorConsent(nonIabData: NonIABData, updated: Bool) {
        print("[Consent] Non-IAB vendor consent updated=\(updated)")
    }

    func didReceiveAdditionalConsent(acData: ACData, updated: Bool) {
        print("[Consent] Additional consent updated=\(updated)")
    }

    func cmpDidError(error: Error) {
        print("[Consent] ERROR: \(error)")
        finishOnce(resolved: false)
    }

    func didReceiveUSRegulationsConsent(usRegData: USRegulationsData) {
        print("[Consent] US regulations: saleOptOut=\(usRegData.SaleOptOut) sharingOptOut=\(usRegData.SharingOptOut)")
        let optedOut = usRegData.SaleOptOut != 0 || usRegData.SharingOptOut != 0
        LPMPrivacySettings.setCCPA(optedOut)
    }

    func didReceiveActionButtonTap(action: ActionButtons) {
        print("[Consent] action button tapped: \(action)")
    }

    func cmpUIStatusChanged(info: DisplayInfo) {
        print("[Consent] UI status changed: displayStatus=\(info.displayStatus.rawValue)")
        if info.displayStatus == .dismissed || info.displayStatus == .hidden {
            finishOnce(resolved: true)
        }
    }

    func userDidMoveToOtherState() {
        print("[Consent] userDidMoveToOtherState")
    }

    // MARK: - CCPADelegate

    func didReceiveCCPAConsent(string: String) {
        // didReceiveUSRegulationsConsent 側の構造化データで setCCPA 済みのため、ここでは記録のみ。
        print("[Consent] US privacy string: \(string)")
    }
}

// MARK: - 国の判定

/// 端末が日本にあるかを、IP アドレスの国で判定する(ダンジョンローグ・深海戦航の RegionCheck と同じ取得先)。
/// 日本と分かったときだけ 7 日間覚えておき、次からは通信しない。
/// 取れないときは App Store の国で判定し、それも無ければ「日本ではない」とみなす(= 同意画面を出す側)。
enum RegionCheck {
    private static let stampKey = "tt_region_japan_ts"
    private static let ttl: TimeInterval = 7 * 24 * 3600

    /// completion はメインスレッドで1回だけ呼ぶ。
    static func isJapan(completion: @escaping (Bool) -> Void) {
        let stamp = UserDefaults.standard.double(forKey: stampKey)
        let age = Date().timeIntervalSince1970 - stamp
        if stamp > 0, age >= 0, age < ttl {
            DispatchQueue.main.async { completion(true) }
            return
        }

        var request = URLRequest(url: URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!)
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let country = ok ? countryCode(fromTrace: data.flatMap { String(data: $0, encoding: .utf8) } ?? "") : nil
            DispatchQueue.main.async {
                if country == "JP" {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: stampKey)
                }
                if let country {
                    completion(country == "JP")
                } else {
                    completion(SKPaymentQueue.default().storefront?.countryCode == "JPN")
                }
            }
        }.resume()
    }

    /// 応答の "loc=JP" の行から国コードを取り出す。無い・不明(XX)なら nil。
    static func countryCode(fromTrace text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("loc=") {
            let code = line.dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased()
            return code.count == 2 && code != "XX" ? code : nil
        }
        return nil
    }
}
