# rinne — architecture

> 再帰的にコードを生成し・自己検証し・実装を完遂する。複数 AI の合議。AI がオーケストレート。
> 複数チームが協働。人間の関与は最小限 — **ただし最小限であって、ゼロではない。**

`rinne`（輪廻＝反復する環）は新しいモデルでも新しいフレームワークでもない。あなたが既に持っている
4 つの部品を 1 本のループに合成し、その上に **唯一足りないもの＝異種モデルの床と監査台帳** を載せただけ。

## 何を合成しているか

| 役割 | 既存の部品 | rinne での位置 |
|---|---|---|
| オーケストレーション / fan-out / pipeline | **Workflow ツール** | `engine/rinne.workflow.js` |
| 自己検証（L0 砦 → validator → 反復、基準凍結） | **loop-protocol.md / loop skill** | エンジンの反復構造そのもの |
| 多数決合議・保守的 tie-break | **kyogi（協議）3-reviewer** | Consensus 段（3 lens） |
| 作業チーム階層 | **heavy / light / research サブエージェント** | 各 `agent()` の model 指定 |

## 唯一の新規価値

`loop-protocol.md` の冒頭（5–7 行目）にあなた自身がこう書いている:

> *「生成も検品も同一 Claude 族のため、Claude が系統的に誤る欠陥は両者が共に見逃す。
>  唯一の外部ガードレールは L0 決定的チェック」*

rinne が足すのは、その「共に見逃す」を埋める **無相関な第三者** だ:

1. **異種モデル床（`floor/floor_audit.sh`・provider-pluggable）** — 非 Claude の独立監査。
   故障が相関しない別系統なら、Claude+Claude が揃って見逃す欠陥を *拾える*。
   provider は model spec で選ぶ: `ollama:`（gemma4 等・ローカル無料・弱い）/ `claude:`（**暫定**・同系統＝
   異系統性ゼロ・**claude-cli-run 経由でサブスク枠**＝SDK クレジットを食わない）/ `codex:`（**本命**・非Claude＋強・要 OPENAI_API_KEY）。
   床は単一ターン Q&A なので TUI ラッパー(claude-cli-run)と相性が良い。
   **現状の既定は `claude:claude-opus-4-8`** — 弱い gemma がノイズばかりだったので暫定で Claude に。
   ただし同系統なので heterogeneity 保証は無い（後述）。本物の床は `codex:` に差し替えた時に戻る。
2. **追記専用の監査台帳（`state/ledger.jsonl`）** — 全決定＋根拠を時系列で append。
   これが「第三者監査」の床を *安価に・非同期に* 成立させる（人間を毎タスクに張り付けずに済む）。

## ループ

```
goal ──▶ ┌──────────────────────────────────────────────────────────────┐
         │  per task, iterate (max N):                                   │
 queue   │                                                              │
  │      │  ① Generate   (Claude/sonnet)  実装を書く                      │
  ▼      │       │                                                      │
 engine  │  ② L0 砦      (deterministic)  test/lint/typecheck ◀── 砦      │
         │       │  fail ─────────────────────────▶ REVISE（票を使わない）│
         │       │  pass                                                │
         │  ③ Consensus  (Claude ×3 lens) 多数決・保守 tie-break          │
         │       │  not-accept ───────────────────▶ REVISE              │
         │       │  accept                                              │
         │  ④ Floor      (gemma4 / 非Claude) 無相関な欠陥候補ジェネレータ   │
         │       │  raw=FAIL                                            │
         │  ⑤ Adjudicate (deterministic)  反例を実行して裁定 ◀── 砦       │
         │       │   confirmed→FAIL / refuted→PASS / 実行不能→UNCERTAIN   │
         │  ⑥ Gate       (gate.mjs, tested)                             │
         │       ├ ACCEPT         → commit-eligible                     │
         │       ├ REVISE         → ①へ（feedback 付き）                  │
         │       ├ HOLD           → requeue                             │
         │       └ ESCALATE_HUMAN → parking lot（人間の唯一の定位置）       │
         └──────────────────────────────────────────────────────────────┘
                     全段が ledger.jsonl に追記される（監査台帳）
```

## 4 つのゲートと、その思想

1. **L0 砦（決定論・必須）** — モデル判断ゼロの機械チェック。`loop-protocol` の「砦は L0」。
   ここが落ちたらモデルの票を 1 つも使わない（トークン節約 + 偽合格の遮断）。
   合格基準（テスト）は **凍結**・generator が触れない（anti-gaming）。
2. **Consensus（Claude 合議）** — kyogi の 3 lens（correctness / architecture / adversary）多数決。
   同票は保守側へ（reject > revise > accept）。同族なので「相関故障」は残る → だから床が要る。
3. **Floor（異種モデル）** — gemma4 は **veto ではない**。理由は下記の実測参照。
   無相関な欠陥 *候補* を出し、その候補を ⑤ の決定論裁定にかける。
4. **Ledger（監査台帳）** — 全決定を append。人間/第三者が *後から* 検証できる。
   これが「連続自律運転」でも accountability の床を保つ仕掛け。

## 実測で設計が変わった点（重要）

プロトタイプ初回、床（gemma4）を正/誤コードに当てた:

- **誤コード → `FAIL`（正答）**: is_prime(1)=True 違反・nth_prime の 0-index ずれ・k<1 ガード欠落を
  具体的に指摘。Claude と別系統が実バグを捕捉 = 床の価値を実証。
- **正コード → も `FAIL`（誤検知）**: gemma4 は理由欄で自分の数式を辿り「correct」「This seems fine」と
  *確認しておきながら*、refute-by-default に引きずられて存在しない欠陥をでっち上げた。

結論: **8B の異種床は再現率は出るが精度が低い。** 盲目的 veto にすると正しい仕事まで人間に
エスカレーションして「人間最小」が崩壊する。だから床を **veto から「欠陥候補ジェネレータ」へ降格**し、
その候補を **決定論的な反例実行**（⑤ Adjudicate）で裁定する設計に変えた。これは
`loop-protocol` の「砦は L0 決定的チェック」へ床の出力を *回収* する動き — fuzzy な異種判断を、
実行可能な決定論チェックへ翻訳している。

## 実行時の完全性 — agent 報告 vs 機械捕捉（独立反証レビューで判明・修正 2026-06-19）

落とし穴: Workflow の制約上スクリプト本体は Bash/fs を直接叩けず、L0・floor・gate.mjs はすべて
**subagent 経由**で走る。素朴に作ると subagent が結果を「報告」するだけになり、決定論的な砦が
**同族 Claude の自己申告**に化ける（haiku が exit code を読み違える / `"action":"ACCEPT"` を捏造し得る）。
これは床を入れた目的（同族相関の排除）を runtime で骨抜きにする。

修正: **ship 判断は driver が機械的に再ゲートする。** `driver/loop.sh` は ACCEPT を honor する前に、
実 artifact に対し **実 L0（本物の exit code）と 実 gate.mjs** を再実行し、その結果で上書きする
（agent 報告が ACCEPT でも実 L0 が落ちれば REVISE に override、ledger に `regate-override` を記録）。
- **機械的に保証**: L0（テスト exit code）と gate の結合ロジック。幻覚は ship を通せない。
- **model 判断のまま（正直に）**: consensus（Claude の意見）と floor 裁定（fuzzy な床主張の解決）。
  本質的に判断であり決定論化できない。だから「裁定は決定論」とは言わない — 実行で接地するよう *指示*
  するが機械強制ではない。機械的砦はあくまで driver の再ゲート＝実 L0。
- **入力の信頼境界**: `l0cmd` は安全文字種に allowlist、`targetDir` の `..` を拒否（driver）。
  `bypassPermissions` 下で task 引数を無検証実行する RCE 経路を塞ぐ。

残る依存（= construct validity の天井そのもの）: **L0 オラクルの網羅性**。穴があれば誤コードが実 L0 を
通過し得る（床＋裁定は穴を確率的にしか塞がない、特に 8B 同族 ensemble では）。デモのオラクルは強化した
（statpack に unsorted/empty median を追加）が、これは「オラクル品質が床より load-bearing」という原則の
例示であって保証ではない。

## 天井（消さないこと）

あなたの memory `self_improving_system_ceiling` の通り、**内部測定には天井がある**:

- 検出器の粒度 ≠ 脅威の粒度（gemma4 は Claude より弱く、別の盲点を持つ）
- construct validity（テストが本当に欲しいものを測っているか）は、L0 でも異種床でも閉じない
- slow / subtle / construct-drift は **異種モデル・人間・第三者監査でしか床にならない**

だから rinne の「人間最小」は **人間ゼロではない**。人間の不可分な定位置は 2 つだけに圧縮した:

1. **goal / spec の供給と、凍結 L0 基準の承認**（入口・低頻度）
2. **`state/escalated.jsonl` の処理 ＋ ledger の定期監査**（出口・低頻度）

その間（生成・検証・合議・床・反復）は完全自律。これが嘘のない「最小」。

## 危険な再帰だけは自動化しない

「再帰的自己改善」のうち、**システムが自分の generator / gate / floor のプロンプトや閾値を書き換える**
種類は、まさに construct-drift（自分の評価軸が静かにズレる）であり、どの内部床でも・異種床でも
検出できない。よって rinne は **自己改変を自動適用しない**。改善案は diff/PR として出すだけで、
**merge は人間** に固定する。6 月の FC 暴走 push の構図（自律が取り返しのつかない外部行動に化ける）へ
退行させないための、設計上の硬い境界。

## 名前（確定）

**rinne（輪廻）** で確定。理由: このシステムの本質は「生成→検証→反復」という**環を回し続ける**こと、
そして各環が前の環の失敗を糧に次を生む（feedback recursion）こと。輪廻＝生死を繰り返す環の語が、
queue を介してタスクが pending↔running↔done を巡り、reject が次の generate に転生する挙動に重なる。
既存命名（madoromi / kizashi / mekiki / yomikatari / gyakuryu）と同じ和語・喚起的の系統。
リポジトリ名・ディレクトリ名も `rinne` で統一済み。

## 実装状況（2026-06-19 拡張で更新）

**実装済み・実証済み**:
- **連続自律運転** — `driver/loop.sh` + headless `claude -p`。fizzbuzz→roman を無人 ACCEPT、エスカレーション0。
- **異種モデル ensemble** — `floor/floor_ensemble.sh`。複数の非Claudeモデルで監査し保守的統合（any FAIL→FAIL、
  recall 優先で実バグを取りこぼさない）。combine 規則は `floor/combine.jq`（単一の正・`ensemble_combine.test.sh` で 6/6 検証）。
  実測で e2b と latest が同じ正コードに割れた＝ensemble の意義を実証。
- **subtask 並列分解** — `engine/decompose.workflow.js`。マルチファイル目標を複数モジュールに分解し
  **並列生成**→`__init__` 統合→同じ gate で検証。statpack(central+spread) を ACCEPT で実証
  （ensemble が誤検知→裁定が `ast.parse`＋runtime identity で反証）。
- **エスカレーション経路** — 床 UNAVAILABLE が解消しないと `ESCALATE_HUMAN`→`escalated.jsonl` に park。実証済み
  （`state/escalated.demo.jsonl`）＝「異種床が無ければ黙って ship せず人間へ」。

**まだ解いていない / 意図的に手動**:
- **worktree 隔離**（`isolation:'worktree'`）は git-repo cwd から起動した時のみ発火する。対話セッションは cwd が
  非 git のため並列生成（distinct file なら無衝突）で実証。本番は headless を target repo 内で起動して有効化する。
  並列生成が同一ファイルを編集し得る場合に必要。`decompose.workflow.js` は `useWorktree` で切替可。
- **床はいま `claude:`（暫定プレースホルダ）＝異系統性ゼロ**。同一系統なので Claude の系統的盲点を床も
  共有する（拾えるのは Opus床 vs Sonnet パネルの tier 差による独立誤りだけ。実測では gemma より遥かに高精度
  ＝誤検知が少なく実バグも捕捉、ただし「系統的盲点」は構造上見えない）。床は provider-pluggable
  （`ollama:`/`claude:`/`codex:`）にしてあり、**heterogeneity 保証は床を `codex:`（非Claude＋強）に
  差し替えた時に戻る**（要 OPENAI_API_KEY、未設定なら UNAVAILABLE で黙って通さない）。多系統 ensemble
  （例 `codex:...,ollama:gemma4:e2b` = OpenAI+Google）が理想形。gemma4 は非Claude だが弱いので当面は退避。
- construct validity の監視は ledger 経由の人間監査に依存（自動化不可・意図的）。
- 自己改変（generator/gate/floor 自身の書換）は自動適用しない（merge 人間固定）。
- 課金（**完全サブスク枠化 実装済み**）: 2 つの engine がある。
  - **`engine/run_task.sh`（bash orchestrator・driver の既定 `RINNE_ENGINE=bash`）** — generate/consensus/
    adjudicate を **per-agent の単一ターン `claude-cli-run`** で、L0/floor/gate を bash で回す。`claude -p`
    も background Workflow も使わない＝**全部サブスク枠**。end-to-end ACCEPT を実測（~1.5分、Workflow 版より速い）。
  - `engine/rinne.workflow.js`（Workflow tool・`RINNE_ENGINE=workflow`） — background Workflow で richer だが
    `claude -p`＝SDK 枠。対話セッションから Workflow tool で回す通常使いに最適（orchestrator はその対話枠）。
  - なぜ素朴な「driver の `claude -p` を `claude-cli-run` に置換」が失敗したか: claude-cli-run は**単一ターン**で
    background Workflow（完了が後ターン）を待てず 30s で UNKNOWN を返す。だから per-agent 単一ターンに分解した。
  - 床(`claude:`)はどちらの engine でも claude-cli-run 経由＝サブスク枠。
- 連続運転は上限付き運用が前提（1タスク ≈ 180–250k subagent tokens）。
