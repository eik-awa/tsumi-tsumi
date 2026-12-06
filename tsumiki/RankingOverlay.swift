//
//  RankingOverlay.swift
//  tsumiki
//
//  みんなのランキング(Firestore, RankingStore 経由)を表示するオーバーレイ。
//  ../nawatobi では「登録フォーム付きの結果画面」と「一覧だけのランキング画面」が
//  別々の画面だったが、tsumi-tsumi のゲーム画面は Canvas 描画のためテキスト入力を
//  埋め込めない。そこで score を渡して呼び出すと(まだ登録可能なスコアの場合のみ)
//  名前入力フォームを上部に出し、登録後そのまま一覧を表示する1枚のオーバーレイに
//  まとめている。score なし、または登録済みスコア以下で呼び出すと一覧だけを表示する。
//

import UIKit

final class RankingOverlay: UIView {

    private enum RankingPeriod: Int { case day = 0, month = 1, all = 2 }

    private let dim = UIView()
    private let card = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let periodControl = UISegmentedControl(items: ["24時間", "今月", "総合"])

    // Submit form
    private let scoreLabel = UILabel()
    private let nameField = UITextField()
    private let submitButton = UIButton(type: .system)
    private let noteLabel = UILabel()
    private let defaultNote = "名前と記録が、このゲームを開いた他の人にも表示されます。"

    // List
    private let scrollView = UIScrollView()
    private let listStack = UIStackView()
    private let statusLabel = UILabel()

    private let closeButton = UIButton(type: .system)

    var onClose: (() -> Void)?

    private let pendingScore: Int?
    private var hasSubmitForm: Bool { pendingScore != nil }
    /// 登録が確定した後は true。フォームを畳んで、二度押しでの余計な登録上限消費を防ぐ。
    private var didSubmitSuccessfully = false
    /// レイアウトで実際にフォーム欄を確保するかどうか。
    private var showsSubmitForm: Bool { hasSubmitForm && !didSubmitSuccessfully }
    private var allEntries: [RankingStore.Entry] = []
    private var currentPeriod: RankingPeriod = .all

    private let cream = UIColor(red: 1, green: 248/255, blue: 236/255, alpha: 1)
    private let accent = UIColor(red: 1, green: 233/255, blue: 184/255, alpha: 1)
    private let pink = UIColor(red: 1, green: 138/255, blue: 148/255, alpha: 1)

    /// score を渡すと(登録済みスコアより高ければ)登録フォーム付きで表示する。
    init(frame: CGRect, score: Int?) {
        self.pendingScore = (score.map { RankingStore.shared.canSubmit(score: $0) } == true) ? score : nil
        super.init(frame: frame)
        setupUI()
        loadBoard(force: false)
        registerForKeyboardNotifications()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - Setup

    private func setupUI() {
        dim.backgroundColor = UIColor(white: 0, alpha: 0.55)
        dim.frame = bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(dim)
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dimTapped)))

        card.backgroundColor = UIColor(red: 27/255, green: 34/255, blue: 71/255, alpha: 0.98)
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1
        card.layer.borderColor = cream.withAlphaComponent(0.18).cgColor
        addSubview(card)

        titleLabel.text = "ランキング"
        titleLabel.textColor = cream
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textAlignment = .center
        card.addSubview(titleLabel)

        // タイトルと「とじる」ボタン以外(サブタイトル・期間タブ・登録フォーム・一覧)は
        // すべて scrollView の中身にする。横向きなど画面が低い場合に固定フレーム同士が
        // 重なってしまうのを避け、収まらない分はスクロールで見せるようにするため。
        scrollView.showsVerticalScrollIndicator = false
        card.addSubview(scrollView)

        subtitleLabel.text = "みんなの記録"
        subtitleLabel.textColor = cream.withAlphaComponent(0.6)
        subtitleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        subtitleLabel.textAlignment = .center
        scrollView.addSubview(subtitleLabel)

        periodControl.selectedSegmentIndex = RankingPeriod.all.rawValue
        periodControl.backgroundColor = cream.withAlphaComponent(0.08)
        periodControl.selectedSegmentTintColor = cream.withAlphaComponent(0.88)
        periodControl.setTitleTextAttributes(
            [.foregroundColor: cream, .font: UIFont.systemFont(ofSize: 12, weight: .medium)],
            for: .normal)
        periodControl.setTitleTextAttributes(
            [.foregroundColor: UIColor(red: 27/255, green: 34/255, blue: 71/255, alpha: 1),
             .font: UIFont.systemFont(ofSize: 12, weight: .semibold)],
            for: .selected)
        periodControl.addTarget(self, action: #selector(periodChanged), for: .valueChanged)
        scrollView.addSubview(periodControl)

        if hasSubmitForm {
            scoreLabel.text = "今回の記録  \(pendingScore ?? 0) 段"
            scoreLabel.textColor = accent
            scoreLabel.font = .systemFont(ofSize: 15, weight: .medium)
            scoreLabel.textAlignment = .center
            scrollView.addSubview(scoreLabel)

            nameField.placeholder = "なまえ"
            nameField.text = RankingStore.shared.myName
            nameField.textColor = cream
            nameField.font = .systemFont(ofSize: 15)
            nameField.backgroundColor = cream.withAlphaComponent(0.1)
            nameField.layer.cornerRadius = 10
            nameField.layer.borderWidth = 1
            nameField.layer.borderColor = cream.withAlphaComponent(0.3).cgColor
            nameField.attributedPlaceholder = NSAttributedString(
                string: "なまえ", attributes: [.foregroundColor: cream.withAlphaComponent(0.4)])
            nameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
            nameField.leftViewMode = .always
            nameField.returnKeyType = .done
            nameField.delegate = self
            scrollView.addSubview(nameField)

            submitButton.setTitle("ランキングに登録", for: .normal)
            submitButton.setTitleColor(UIColor(red: 27/255, green: 34/255, blue: 71/255, alpha: 1), for: .normal)
            submitButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
            submitButton.backgroundColor = cream.withAlphaComponent(0.92)
            submitButton.layer.cornerRadius = 10
            submitButton.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)
            scrollView.addSubview(submitButton)

            noteLabel.text = defaultNote
            noteLabel.textColor = cream.withAlphaComponent(0.55)
            noteLabel.font = .systemFont(ofSize: 10.5)
            noteLabel.textAlignment = .center
            noteLabel.numberOfLines = 2
            scrollView.addSubview(noteLabel)
        }

        listStack.axis = .vertical
        listStack.spacing = 6
        scrollView.addSubview(listStack)

        statusLabel.textColor = cream.withAlphaComponent(0.6)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.text = "読み込み中…"
        scrollView.addSubview(statusLabel)

        closeButton.setTitle("とじる", for: .normal)
        closeButton.setTitleColor(cream, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        closeButton.layer.cornerRadius = 10
        closeButton.layer.borderWidth = 1
        closeButton.layer.borderColor = cream.withAlphaComponent(0.4).cgColor
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        card.addSubview(closeButton)
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let w: CGFloat = min(bounds.width - 40, 340)
        let formH: CGFloat = showsSubmitForm ? 168 : 0
        let idealListH: CGFloat = 240
        let headerH: CGFloat = 108   // タイトル分の 46 を除いた、サブタイトル+期間タブ+余白
        let closeAreaH: CGFloat = 76 // 「とじる」ボタン+上下の余白
        let maxCardH = bounds.height - 48

        // 横向きなど画面が低い場合は一覧の高さを詰める。それでも収まらない分は
        // scrollView 自体がスクロールするので、ボタンやフォームが重なることはない。
        let listH = max(min(idealListH, maxCardH - 46 - headerH - formH - closeAreaH), 100)
        let h: CGFloat = min(46 + headerH + formH + listH + closeAreaH, maxCardH)
        card.frame = CGRect(x: (bounds.width - w) / 2, y: max((bounds.height - h) / 2, 24), width: w, height: h)

        titleLabel.frame = CGRect(x: 0, y: 18, width: w, height: 28)

        let closeH: CGFloat = 42
        let closeBottomMargin: CGFloat = 14
        let closeTopMargin: CGFloat = 14
        closeButton.frame = CGRect(x: 24, y: card.bounds.height - closeH - closeBottomMargin, width: w - 48, height: closeH)

        let scrollTop: CGFloat = 46
        let scrollBottom = closeButton.frame.minY - closeTopMargin
        scrollView.frame = CGRect(x: 0, y: scrollTop, width: w, height: max(scrollBottom - scrollTop, 80))

        // 以下は scrollView 内のローカル座標(0 起点)。
        subtitleLabel.frame = CGRect(x: 0, y: 0, width: w, height: 16)
        periodControl.frame = CGRect(x: 20, y: 22, width: w - 40, height: 32)

        var y: CGFloat = 62
        if showsSubmitForm {
            scoreLabel.frame = CGRect(x: 24, y: y, width: w - 48, height: 20)
            y += 26
            nameField.frame = CGRect(x: 24, y: y, width: w - 48, height: 42)
            y += 50
            submitButton.frame = CGRect(x: 24, y: y, width: w - 48, height: 42)
            y += 50
            noteLabel.frame = CGRect(x: 24, y: y, width: w - 48, height: 28)
            y += 36
        }

        let listTop = y + 6
        statusLabel.frame = CGRect(x: 16, y: listTop + 20, width: w - 32, height: 60)
        layoutListStack(top: listTop)
    }

    private func layoutListStack(top: CGFloat) {
        let rowH: CGFloat = 34
        let listStackW = scrollView.bounds.width - 32
        listStack.frame = CGRect(x: 16, y: top, width: listStackW, height: CGFloat(listStack.arrangedSubviews.count) * (rowH + listStack.spacing))
        let contentH = top + max(listStack.frame.height, listStack.arrangedSubviews.isEmpty ? 80 : 0)
        scrollView.contentSize = CGSize(width: scrollView.bounds.width, height: max(contentH, scrollView.bounds.height))
    }

    // MARK: - Filtering

    private func currentMonthPrefix() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: Date())
    }

    private func filteredEntries(from entries: [RankingStore.Entry]) -> [RankingStore.Entry] {
        switch currentPeriod {
        case .day:
            let cutoff = Date().timeIntervalSince1970 - 86400
            return entries.filter { $0.timestamp >= cutoff }
        case .month:
            let prefix = currentMonthPrefix()
            return entries.filter { $0.dateStr.hasPrefix(prefix) }
        case .all:
            return entries
        }
    }

    // MARK: - Board

    private func loadBoard(force: Bool) {
        statusLabel.isHidden = false
        statusLabel.text = "読み込み中…"
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        RankingStore.shared.fetchBoard(force: force) { [weak self] entries in
            self?.render(entries: entries)
        }
    }

    private func render(entries: [RankingStore.Entry]) {
        allEntries = entries
        let display = filteredEntries(from: entries)
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !display.isEmpty else {
            statusLabel.isHidden = false
            statusLabel.text = currentPeriod == .all
                ? "まだ誰も登録していない。\n一番乗りのチャンス。"
                : "この期間の記録はまだありません。"
            setNeedsLayout()
            return
        }
        statusLabel.isHidden = true
        let myName = RankingStore.shared.myName
        for (i, entry) in display.prefix(10).enumerated() {
            let isMine = !myName.isEmpty && entry.name == myName
            listStack.addArrangedSubview(makeRow(rank: i + 1, entry: entry, isTop: i < 3, isMine: isMine))
        }
        setNeedsLayout()
    }

    private func makeRow(rank: Int, entry: RankingStore.Entry, isTop: Bool, isMine: Bool) -> UIView {
        let row = UIView()
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        if isMine {
            row.backgroundColor = accent.withAlphaComponent(0.16)
            row.layer.cornerRadius = 8
        }

        let rankLabel = UILabel()
        rankLabel.text = "\(rank)"
        rankLabel.font = .systemFont(ofSize: 14, weight: isTop ? .bold : .regular)
        rankLabel.textColor = isTop ? accent : cream.withAlphaComponent(0.75)
        rankLabel.textAlignment = .left

        let nameLabel = UILabel()
        nameLabel.text = entry.name
        nameLabel.font = .systemFont(ofSize: 14, weight: isMine ? .semibold : .regular)
        nameLabel.textColor = cream
        nameLabel.lineBreakMode = .byTruncatingTail

        let scoreLabel = UILabel()
        scoreLabel.text = "\(entry.score)"
        scoreLabel.font = .systemFont(ofSize: 14, weight: .medium)
        scoreLabel.textColor = cream
        scoreLabel.textAlignment = .right

        [rankLabel, nameLabel, scoreLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview($0)
        }
        NSLayoutConstraint.activate([
            rankLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
            rankLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 26),

            scoreLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
            scoreLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            scoreLabel.widthAnchor.constraint(equalToConstant: 50),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: scoreLabel.leadingAnchor, constant: -6),
            nameLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    // MARK: - Actions

    @objc private func dimTapped() {
        nameField.resignFirstResponder()
        onClose?()
    }
    @objc private func closeTapped() {
        nameField.resignFirstResponder()
        onClose?()
    }

    @objc private func periodChanged() {
        currentPeriod = RankingPeriod(rawValue: periodControl.selectedSegmentIndex) ?? .all
        render(entries: allEntries)
    }

    @objc private func submitTapped() {
        nameField.resignFirstResponder()
        let name = nameField.text ?? ""
        guard let score = pendingScore else { return }

        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            nameField.becomeFirstResponder()
            return
        }
        if RankingStore.shared.looksLikePII(name) {
            showNote("電話番号やメールアドレスなど、個人情報になる文字列は登録できません。", isError: true)
            nameField.becomeFirstResponder()
            return
        }
        if RankingStore.shared.looksInappropriate(name) {
            showNote("その名前は登録できません。他の名前をお試しください。", isError: true)
            nameField.becomeFirstResponder()
            return
        }
        if !RankingStore.shared.canSubmitToday() {
            showNote("本日の登録上限（10回）に達しました。また明日どうぞ。", isError: true)
            return
        }

        showNote(defaultNote, isError: false)
        submitButton.isEnabled = false
        submitButton.setTitle("登録中…", for: .normal)

        RankingStore.shared.submit(name: name, score: score) { [weak self] result in
            guard let self else { return }
            self.submitButton.isEnabled = true
            self.submitButton.setTitle("ランキングに登録", for: .normal)
            switch result {
            case .success(let entries):
                // 登録確定。フォームを畳んで一覧だけの表示に切り替える
                // (成功後もフォームが出たままだと、連打で毎回1日の上限を消費してしまうため)。
                self.didSubmitSuccessfully = true
                self.scoreLabel.isHidden = true
                self.nameField.isHidden = true
                self.submitButton.isHidden = true
                self.noteLabel.isHidden = true
                self.setNeedsLayout()
                self.render(entries: entries)
            case .failure(.emptyName):
                self.nameField.becomeFirstResponder()
            case .failure(.containsPII):
                self.showNote("電話番号やメールアドレスなど、個人情報になる文字列は登録できません。", isError: true)
            case .failure(.containsInappropriateContent):
                self.showNote("その名前は登録できません。他の名前をお試しください。", isError: true)
            case .failure(.dailyLimitReached):
                self.showNote("本日の登録上限（10回）に達しました。また明日どうぞ。", isError: true)
            case .failure(.writeFailed):
                self.showNote("通信状態が不安定なようです。少し待ってからもう一度お試しください。", isError: true)
            case .failure(.nameHasHigherOrEqualScore):
                self.showNote("「\(name)」には、これより高いか同じ記録が既に登録されています。別の名前でお試しください。", isError: true)
            }
        }
    }

    private func showNote(_ text: String, isError: Bool) {
        noteLabel.text = text
        noteLabel.textColor = isError ? pink : cream.withAlphaComponent(0.55)
    }

    // MARK: - Keyboard

    private func registerForKeyboardNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillShow(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = card.frame.maxY - (bounds.height - frame.height) + 12
        guard overlap > 0 else { return }
        UIView.animate(withDuration: 0.25) { self.card.transform = CGAffineTransform(translationX: 0, y: -overlap) }
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        UIView.animate(withDuration: 0.25) { self.card.transform = .identity }
    }
}

// MARK: - UITextFieldDelegate

extension RankingOverlay: UITextFieldDelegate {
    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let current = (textField.text ?? "") as NSString
        let updated = current.replacingCharacters(in: range, with: string)
        return updated.count <= 10
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
