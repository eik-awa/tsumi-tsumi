//
//  RankingStore.swift
//  tsumiki
//
//  Firebase Firestore を使った「みんなのランキング」+ 端末内の自己ベスト・提出履歴の管理。
//  ../nawatobi の StorageBridge / ranking 仕様(端末内=UserDefaults, グローバル=Firestore、
//  名前ごとに最高スコアのみ保持、10分キャッシュ、1日10回までの登録上限、簡易的な個人情報チェック)
//  を踏襲する。Firestore への保存形式だけは、WKWebView 経由の汎用 KV ブリッジ(JSON文字列を
//  1フィールドに詰める方式)ではなく、ネイティブ実装らしく配列フィールドへ直接書き込む形に
//  している(挙動は同一)。
//
//  ★ランキング全体を1ドキュメントに配列で持つ構成のまま、データ消失を構造的に防ぐため、
//  登録(submit)は「読む→自分の分だけ差分反映→書く」を Firestore のトランザクションで
//  1つの原子的操作として行う(詳細は submit() のコメントを参照)。
//
//  GoogleService-Info.plist が未設置 / Firebase 未初期化の場合はクラッシュを避け、
//  端末内保存にフォールバックする(ランキングはその端末だけで完結する)。
//

import Foundation
import FirebaseCore
import FirebaseFirestore

final class RankingStore {
    static let shared = RankingStore()

    struct Entry {
        let name: String
        let score: Int
        let timestamp: Double
        let dateStr: String
    }

    enum SubmitError: Error {
        case emptyName
        case containsPII
        case containsInappropriateContent
        case dailyLimitReached
        /// オフライン・競合の再試行上限超過(通信不安定時など)で書き込み自体が失敗した場合。
        /// この場合サーバー上の既存データは一切変更されていない(何も書き込まれていない)。
        case writeFailed
        /// 同じ名前で、既にこのスコア以上の記録が登録されている(別端末からの登録・
        /// 既に登録済みのスコアへの連打など)。エラーではなく「更新の必要が無かった」状態。
        /// この場合は書き込みを一切行わず、1日の登録上限も消費しない。
        case nameHasHigherOrEqualScore
    }

    private let collectionName = "tsumiki_kv"
    // 旧バージョン(〜1.9)は読み取り失敗時に "board" を丸ごと上書きしてしまうバグを
    // 抱えていた(2026/10 に全消失が発生)。ドキュメントを切り替えることで、まだこの
    // 旧バージョンを使っている端末が今後も "board" に書き込み続けても、トランザクション
    // 方式に直した現行バージョンの "board_v2" には一切影響しないようにしている。
    // ("board" 側は今後読み書きせず、静かに見捨てる。Firestore のセキュリティルールは
    // tsumiki_kv/{docId} のワイルドカードなので、ドキュメント名を変えるだけで追加のルール
    // 変更は不要なはず。)
    private let boardDocID = "board_v2"
    private let dailyLimit = 10
    private let boardCacheInterval: TimeInterval = 10 * 60

    private let nameKey = "tsumiki.ranking.name"
    private let bestKey = "tsumiki.ranking.best"
    private let submittedKey = "tsumiki.ranking.submitted"
    private let quotaDateKey = "tsumiki.ranking.quotaDate"
    private let quotaCountKey = "tsumiki.ranking.quotaCount"
    private let localBoardKey = "tsumiki.ranking.localBoard"

    /// Firebase が未設定(GoogleService-Info.plist なし等)なら nil のままで、常に端末内保存にフォールバックする。
    private lazy var firestore: Firestore? = FirebaseApp.app() != nil ? Firestore.firestore() : nil

    private var board: [Entry] = []
    private var boardFetchedAt: Date?

    private init() {}

    // MARK: - Me (端末内)

    var myName: String {
        get { UserDefaults.standard.string(forKey: nameKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: nameKey) }
    }

    private(set) var myBest: Int {
        get { UserDefaults.standard.integer(forKey: bestKey) }
        set { UserDefaults.standard.set(newValue, forKey: bestKey) }
    }

    private(set) var mySubmittedScore: Int {
        get { UserDefaults.standard.integer(forKey: submittedKey) }
        set { UserDefaults.standard.set(newValue, forKey: submittedKey) }
    }

    /// スコアが 1 以上あれば何度でも登録できる。
    /// 同名の場合は高い方のスコアだけを保持するため、低いスコアを送っても
    /// 既存の最高記録が上書きされることはない(submit() のマージ処理を参照)。
    func canSubmit(score: Int) -> Bool {
        score > 0
    }

    // MARK: - 個人情報チェック

    /// 電話番号やメールアドレスなど、他の人にも見えるランキングに個人情報が
    /// 載らないよう、登録前に簡易チェックする(数字の連続7桁以上 or @ を含む)。
    func looksLikePII(_ name: String) -> Bool {
        let digitCount = name.unicodeScalars.filter {
            (0x30...0x39).contains($0.value) || (0xFF10...0xFF19).contains($0.value) // 半角/全角数字
        }.count
        return digitCount >= 7 || name.contains("@")
    }

    // MARK: - 不適切な語のチェック

    /// カタカナ→ひらがな変換 + 小文字化で表記ゆれ(カタカナ/ひらがな・大文字/小文字)を
    /// 簡易的に吸収してから比較する代表的な不適切語リスト。完全な検閲ではなく、
    /// 誰の目にも触れるランキングに載せるべきでない語の代表例のみを弾く簡易チェック。
    private static let bannedSubstrings: [String] = [
        // 排泄物系
        "うんこ", "うんち", "くそ", "shit",
        // 性的な語
        "おなにー", "おなにい", "まんこ", "ちんこ", "ちんぽ", "せっくす", "sex",
        // 死・暴力を直接示唆する語
        "しね", "ころす", "fuck",
    ]

    private static func normalized(_ s: String) -> String {
        (s.applyingTransform(.hiraganaToKatakana, reverse: true) ?? s).lowercased()
    }

    /// 他の人にも見えるランキングに下品・不適切な語が載らないよう、登録前に簡易チェックする。
    func looksInappropriate(_ name: String) -> Bool {
        let normalized = Self.normalized(name)
        return Self.bannedSubstrings.contains { normalized.contains(Self.normalized($0)) }
    }

    // MARK: - 1日の登録上限

    private func todayStr() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: Date())
    }

    func canSubmitToday() -> Bool {
        let ud = UserDefaults.standard
        guard ud.string(forKey: quotaDateKey) == todayStr() else { return true }
        return ud.integer(forKey: quotaCountKey) < dailyLimit
    }

    private func useQuota() {
        let ud = UserDefaults.standard
        let today = todayStr()
        let count = (ud.string(forKey: quotaDateKey) == today ? ud.integer(forKey: quotaCountKey) : 0) + 1
        ud.set(today, forKey: quotaDateKey)
        ud.set(count, forKey: quotaCountKey)
    }

    // MARK: - ランキング取得(閲覧用)

    /// 10分間はメモリキャッシュを使い、Firestore の読み取り回数を抑える。
    /// これは閲覧専用の読み取りで、登録(submit)はこのキャッシュを一切経由しない
    /// (経由すると、電波不良等で読み込みが古い/空のまま登録した際に全体を巻き戻してしまうため)。
    func fetchBoard(force: Bool = false, completion: @escaping ([Entry]) -> Void) {
        if !force, let fetchedAt = boardFetchedAt, Date().timeIntervalSince(fetchedAt) < boardCacheInterval {
            completion(board)
            return
        }
        readRawBoard { [weak self] raw in
            guard let self else { return }
            self.board = self.parsedEntries(raw)
            self.boardFetchedAt = Date()
            DispatchQueue.main.async { completion(self.board) }
        }
    }

    // MARK: - 登録

    /// 名前とスコアをランキングへ登録する。個人情報・不適切な語のチェック、1日の上限チェックを
    /// 経てから、Firestore(未設定なら端末内)へ「差分」で書き込む。
    ///
    /// ★データ消失対策(重要):
    /// 以前は「まず全体を読み → 手元で自分の分だけマージ → 全体を書き戻す」という2段階の
    /// 処理だったため、(1)読み込みが電波不良等で失敗すると空/古いデータのまま全体を
    /// 上書きしてしまう、(2)複数人がほぼ同時に登録すると後に書き込んだ方が先の登録を
    /// 消してしまう、という2つの経路でランキング全体が消失し得た。
    ///
    /// 今回、Firestore の `runTransaction` を使い「読む→差分反映→書く」を1つの原子的操作に
    /// まとめることで、この2つを構造的に無くしている:
    /// - 読み込みが失敗した場合、トランザクション全体が書き込みを一切試みずにエラーで終わる
    ///   (`writeFailed` を返す)。サーバー上の既存データは一切変更されない。
    /// - 他の端末が読み込みと書き込みの間に割り込んで先に書き込んだ場合、Firestore が
    ///   それを検知して最新のデータでブロックを自動的に再実行する(最大5回)。
    ///   そのため「後勝ちで前の登録が消える」ことも起きない。
    /// - 自分の名前に一致するエントリ以外は一切書き換えない(差分更新)。名前が一致しない
    ///   他の全エントリ、あるいは将来のスキーマ変更等でこちらが解釈できない形のエントリも、
    ///   読み込んだ生データをそのまま素通しするだけなので失われない。
    func submit(name rawName: String, score: Int, completion: @escaping (Result<[Entry], SubmitError>) -> Void) {
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        guard !name.isEmpty else {
            completion(.failure(.emptyName))
            return
        }
        guard !looksLikePII(name) else {
            completion(.failure(.containsPII))
            return
        }
        guard !looksInappropriate(name) else {
            completion(.failure(.containsInappropriateContent))
            return
        }
        guard canSubmitToday() else {
            completion(.failure(.dailyLimitReached))
            return
        }

        let newRawEntry: [String: Any] = [
            "n": name, "s": score, "t": Date().timeIntervalSince1970, "d": todayStr(),
        ]

        guard let firestore else {
            // Firebase未設定: 端末内のみで完結する。同一プロセス内の逐次処理なので
            // 複数プロセスからの競合は起こり得ず、読み込み→マージ→書き込みで問題ない。
            readRawBoard { [weak self] raw in
                guard let self else { return }
                guard self.shouldUpdate(raw, name: name, score: score) else {
                    DispatchQueue.main.async { completion(.failure(.nameHasHigherOrEqualScore)) }
                    return
                }
                let merged = self.mergedRaw(raw, newEntry: newRawEntry, name: name, score: score)
                self.writeRawBoard(merged) {
                    DispatchQueue.main.async { self.finishSubmit(name: name, score: score, raw: merged, completion: completion) }
                }
            }
            return
        }

        let docRef = firestore.collection(collectionName).document(boardDocID)
        firestore.runTransaction({ [weak self] transaction, errorPointer -> Any? in
            guard let self else { return nil }
            let snapshot: DocumentSnapshot
            do {
                snapshot = try transaction.getDocument(docRef)
            } catch let error as NSError {
                // 読み込み自体が失敗(オフライン等)。ここで nil を返すと setData は一切
                // 呼ばれず、トランザクションはこのエラーのまま失敗する。既存データは無傷。
                errorPointer?.pointee = error
                return nil
            }
            let raw = snapshot.data()?["entries"] as? [[String: Any]] ?? []

            // 同名で既にこのスコア以上の記録があるなら、何も書き込まない
            // (連打・別端末からの重複登録で1日の上限だけ無駄に消費するのを防ぐ)。
            guard self.shouldUpdate(raw, name: name, score: score) else {
                return ["entries": raw, "updated": false] as [String: Any]
            }

            let merged = self.mergedRaw(raw, newEntry: newRawEntry, name: name, score: score)
            transaction.setData(["entries": merged], forDocument: docRef)
            return ["entries": merged, "updated": true] as [String: Any]
        }, completion: { [weak self] result, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    print("[RankingStore] submit transaction failed: \(error)")
                    completion(.failure(.writeFailed))
                    return
                }
                let dict = result as? [String: Any] ?? [:]
                let raw = dict["entries"] as? [[String: Any]] ?? []
                guard dict["updated"] as? Bool == true else {
                    // 書き込みは行われていない(サーバー上のデータは無傷)。表示だけ最新化する。
                    self.board = self.parsedEntries(raw)
                    self.boardFetchedAt = Date()
                    completion(.failure(.nameHasHigherOrEqualScore))
                    return
                }
                self.finishSubmit(name: name, score: score, raw: raw, completion: completion)
            }
        })
    }

    /// 同名の既存エントリが無い、またはあっても今回のスコアの方が高い場合のみ true。
    /// false の場合は書き込みを一切行わない(1日の登録上限も消費しない)。
    private func shouldUpdate(_ raw: [[String: Any]], name: String, score: Int) -> Bool {
        guard let existingScore = raw.first(where: { ($0["n"] as? String) == name })?["s"] as? Int else {
            return true
        }
        return score > existingScore
    }

    /// 読み込んだ生データ配列に、名前が一致する既存エントリがあれば「スコアが上回っている
    /// 時だけ」置き換え、無ければ末尾に追加した新しい生データ配列を返す。
    /// 一致しない他の全エントリ(将来のスキーマ変更等で解釈できない形のものも含む)には
    /// 一切手を加えず、そのまま素通しする。
    private func mergedRaw(_ raw: [[String: Any]], newEntry: [String: Any], name: String, score: Int) -> [[String: Any]] {
        var result = raw
        if let idx = result.firstIndex(where: { ($0["n"] as? String) == name }) {
            let existingScore = result[idx]["s"] as? Int ?? Int.min
            if score > existingScore {
                result[idx] = newEntry
            }
        } else {
            result.append(newEntry)
        }
        return result
    }

    /// 書き込みが確定した後にだけ、端末内の状態(1日の上限・自己ベスト・提出済みスコア)を
    /// 更新する。書き込みが失敗した場合はこれらを一切変更しない(失敗した登録で1日の
    /// 上限だけ消費してしまう、といった不整合を防ぐ)。
    private func finishSubmit(
        name: String, score: Int, raw: [[String: Any]],
        completion: @escaping (Result<[Entry], SubmitError>) -> Void
    ) {
        useQuota()
        myName = name
        mySubmittedScore = score
        if score > myBest { myBest = score }

        board = parsedEntries(raw)
        boardFetchedAt = Date()
        completion(.success(board))
    }

    private func parsedEntries(_ raw: [[String: Any]]) -> [Entry] {
        raw.compactMap { dict -> Entry? in
            guard let name = dict["n"] as? String, let score = dict["s"] as? Int else { return nil }
            return Entry(
                name: name,
                score: score,
                timestamp: dict["t"] as? Double ?? 0,
                dateStr: dict["d"] as? String ?? ""
            )
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.timestamp < $1.timestamp }
    }

    // MARK: - 永続化(Firestore / 端末内フォールバック)

    private func readRawBoard(completion: @escaping ([[String: Any]]) -> Void) {
        guard let firestore else {
            if let data = UserDefaults.standard.data(forKey: localBoardKey),
               let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                completion(raw)
            } else {
                completion([])
            }
            return
        }
        firestore.collection(collectionName).document(boardDocID).getDocument { [weak self] snapshot, error in
            if let error {
                print("[RankingStore] fetch failed: \(error)")
                // 閲覧専用の読み取り失敗。メモリキャッシュを見せておく(書き込みには使わない)。
                let fallback = self?.board.map { ["n": $0.name, "s": $0.score, "t": $0.timestamp, "d": $0.dateStr] as [String: Any] } ?? []
                completion(fallback)
                return
            }
            completion(snapshot?.data()?["entries"] as? [[String: Any]] ?? [])
        }
    }

    private func writeRawBoard(_ raw: [[String: Any]], completion: @escaping () -> Void) {
        guard let firestore else {
            if let data = try? JSONSerialization.data(withJSONObject: raw) {
                UserDefaults.standard.set(data, forKey: localBoardKey)
            }
            completion()
            return
        }
        firestore.collection(collectionName).document(boardDocID).setData(["entries": raw]) { error in
            if let error { print("[RankingStore] write failed: \(error)") }
            completion()
        }
    }
}
