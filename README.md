# rinne （輪廻）— recursive self-verifying code engine

[![CI](https://github.com/akihidem/rinne/actions/workflows/ci.yml/badge.svg)](https://github.com/akihidem/rinne/actions/workflows/ci.yml)

複数 AI が合議し、AI がオーケストレートし、人間の関与を最小化して、コードを
**生成 → 自己検証 → 完遂** するシステムのプロトタイプ。新規フレームワークではなく、
既存スタック（Workflow / loop-protocol / kyogi / サブエージェント）を 1 本のループに
**合成** し、唯一足りなかった **異種モデルの床** と **監査台帳** を足したもの。

設計の全体像と「天井」の議論は **[ARCHITECTURE.md](./ARCHITECTURE.md)** を読むこと（必読）。

## 一行で

> L0 決定的チェックを砦に、Claude 3-reviewer が合議し、**非 Claude の gemma4 が無相関な床**として
> 欠陥候補を出し、その候補を **決定論的な反例実行で裁定**して、ACCEPT / REVISE / 人間エスカレーションを
> 全て台帳に残しながら自律で回す。

## レイアウト

```
engine/rinne.workflow.js     合成エンジン（単一ファイル）: generate→L0→consensus→floor→adjudicate→gate
engine/decompose.workflow.js マルチファイル: decompose→並列generate→integrate→…→gate（subtask並列分解）
engine/run_task.sh           bashオーケストレータ engine: per-agent claude-cli-run + bash gates＝全サブスク枠（driver既定）
floor/floor_audit.sh         床(単体・provider-pluggable): ollama:/claude:/codex: → {verdict,issues}（refute-by-default）
floor/floor_ensemble.sh      床(ensemble): 複数モデル/プロバイダで監査し保守的統合（any FAIL→FAIL）
floor/combine.jq             ensemble 統合規則の単一の正（floor_ensemble と test が共用）
floor/ensemble_combine.test.sh  combine 規則の決定論テスト（Ollama 不要・6 ケース）
gate/gate.mjs                ゲート判定の単一の正（L0砦 + kyogi保守tie-break + 床4値）。CLI兼ライブラリ
gate/gate.test.mjs           gate の単体テスト ＝ rinne 自身の L0 砦（dogfooding・9/9）
driver/loop.sh               連続自律運転: queue→engine(既定=run_task.sh/サブスク枠)→実L0+実gate再ゲート→台帳→requeue/park
state/queue.seed.json        タスク投入のシード（committed）。実行時は queue.json に複製（gitignored）
state/ledger.demo.jsonl      ACCEPT デモの監査台帳証跡（committed）
state/escalated.demo.jsonl   ESCALATE_HUMAN デモの park 証跡（committed）
.scratch/                    凍結オラクル付きデモ課題（primes / fizzbuzz / roman / statpack / escalate-demo）
```

## クイックスタート

```bash
# 0) オフライン全テスト（ライブモデル不要・CI と同一）: gate/合議/floor/engine/driver + shellcheck
bash test/run-all.sh

# 1) ゲート砦（rinne 自身の L0）単体
cd gate && node --test ./gate.test.mjs

# 2) 異種モデル床を単体で叩く（Ollama に gemma4 が要る）
bash floor/floor_audit.sh .scratch/primes/SPEC.md .scratch/primes/primes.py | jq .

# 3) エンジンを 1 タスク回す（このリポでは Claude Code から Workflow ツールで invoke）
#    args: { goal, targetDir, implFile, specPath, l0cmd, repoRoot, maxIter }

# 4) 連続自律運転（headless）。まずは安全に dry-run:
RINNE_DRY_RUN=1 RINNE_MAX_TASKS=1 bash driver/loop.sh
#    本番: bash driver/loop.sh   （cc -p でエンジンを無人駆動・ESCALATE_HUMAN だけ人間へ）
```

## 人間の定位置（＝「最小」の中身）

連続自律運転でも、人間は 2 点だけに圧縮される（理由は ARCHITECTURE「天井」節）:

1. **入口** — goal/spec の供給と、凍結 L0 基準の承認
2. **出口** — `state/escalated.jsonl`（自律で確定できなかったもの）の処理と、ledger の定期監査

**自己改変（generator/gate/floor 自身の書き換え）は自動適用しない。** 改善案は diff で出すだけ、
merge は人間固定。これは construct-drift と FC 暴走への退行を防ぐ硬い境界（ARCHITECTURE 参照）。

## ステータス

プロトタイプ。検証済み:
- `gate.mjs` 単体テスト 9/9 PASS
- 異種床 `floor_audit.sh` が誤コードを FAIL・正コードを誤検知 → **その実測から裁定段を設計**
- エンジンがトイ課題を end-to-end で駆動（下記デモ参照）

未了 / 意図的に手動: subtask 並列分解、床の多モデル ensemble、construct validity 監視（人間依存）。

## デモ結果（end-to-end, 実測 2026-06-19）

トイ課題（`is_prime` / `nth_prime` を凍結オラクルに通す）でエンジンを 1 本回した結果。
**8 agents / 180,923 subagent tokens / 54 tool-uses / 270s / iter 1 で ACCEPT。**

| 段 | 結果 |
|---|---|
| ① Generate | sqrt 試し割り + 線形探索で実装 |
| ② L0 砦 | **pass**（`python3 test_primes.py` exit 0。※リポ管理者が独立に再実行して確認） |
| ③ Consensus | **accept**（correctness / architecture / adversary 3/3） |
| ④ Floor (gemma4) | **raw=FAIL** ← 誤検知（「nth_prime が k+1 番目を返す」と主張） |
| ⑤ Adjudicate | **PASS** ← 反例を実行して床を反証 |
| ⑥ Gate | **ACCEPT**（commit-eligible） |

裁定段が床の誤検知を潰した証拠（ledger より）:

> evidence: Ran `python3 test_primes.py` — exit 0. Ad-hoc checks confirmed nth_prime(1)==2,
> (2)==3, (6)==13, (100)==541, (1000)==7919, all matching SPEC. The auditor's causal claim is
> wrong: `candidate += 1` executes BEFORE `if is_prime(candidate)`, so when count reaches k the
> while-condition fails with candidate still holding the k-th prime. **No off-by-one exists.**

→ **設計が狙い通り作動した**: 無相関な床がノイズを出しても、決定論的な反例実行が正しいコードを救い、
人間にエスカレーションせず自律で ACCEPT した（＝「人間最小」が偽合格にも偽エスカレーションにもならない）。
完全な ledger は [`state/ledger.demo.jsonl`](./state/ledger.demo.jsonl)。

### 無人連続運転（headless, 実測 2026-06-19）

`driver/loop.sh` を上限2タスクで実行。各タスクは headless `claude -p --permission-mode bypassPermissions`
がエンジンを駆動。**人手介入ゼロで2タスクを連続処理、エスカレーション0件**:

```
[02:43:25] picked task: fizzbuzz-001
[02:49:26] task fizzbuzz-001 -> ACCEPT          (iter1: L0✓ consensus✓ floor PASS)
[02:49:31] picked task: roman-001               ← 無人で自動 pick
[02:52:26] task roman-001 -> ACCEPT
[02:52:26] max tasks reached
```

両生成コードはリポ管理者が独立に L0 再実行して検証済み（to_roman(1994)=MCMXCIV /
fizzbuzz(100) 長さ100・index14=FizzBuzz 等）。`cc` は実はこのマシンでは C コンパイラなので、
driver は `claude` を明示解決する（過去のエイリアス前提が headless で壊れていたのを修正）。

### 拡張デモ（2026-06-19・実測）

**① エスカレーション経路** — 床を意図的にオフライン（不在モデル）にして driver 実行 →
`floor=UNAVAILABLE` が解消せず **`ESCALATE_HUMAN`**、`escalated.jsonl` に park。
「異種床が無ければ自律確定を拒否して人間へ」を実証（`state/escalated.demo.jsonl`）。

**② subtask 並列分解**（`engine/decompose.workflow.js`）— `statpack`（mean/median/variance/stdev）を
`central.py` + `spread.py` に**分解して並列生成**し `__init__.py` で統合 → L0✓ → 同じ gate で **ACCEPT**。
11 agents/256s。独立に L0 再実行・`statpack.mean is central.mean == True` を確認。

**③ 床 ensemble**（`floor/floor_ensemble.sh`）— 複数の非Claudeモデルで監査し保守統合。combine 規則は
決定論テスト 6/6 PASS。実測で `gemma4:e2b=PASS` と `gemma4:latest=FAIL` が**同じ正コードに割れ**、
ensemble は保守的に FAIL→裁定が `ast.parse`＋runtime identity で latest の虚偽を反証→ACCEPT。
**床のプロバイダ方針（2026-06-19 更新）**: 床は provider-pluggable（`ollama:`/`claude:`/`codex:`）。
弱い gemma 8B がノイズばかりだったので **現状の既定は `claude:claude-opus-4-8`（暫定）** — 実測で
gemma より遥かに高精度（buggy→FAIL/good→PASS を誤検知なく判定）。ただし**同系統＝異系統性ゼロ**で、
Claude の系統的盲点は床も共有する（拾えるのは tier 差の独立誤りのみ）。**本物の床は `codex:`（非Claude＋強）に
差し替えた時に戻る**（要 `OPENAI_API_KEY`、未設定なら UNAVAILABLE で黙って通さない）。理想は多系統 ensemble
（`codex:...,ollama:gemma4:e2b` = OpenAI+Google）。詳細は [ARCHITECTURE.md](./ARCHITECTURE.md)。

**完全性・安全性（独立反証レビューで硬化, 2026-06-19）**: Workflow 内の L0/gate は subagent の「報告」越し
なので、ship 判断は **driver が実 L0 + 実 gate.mjs を機械再ゲート**して上書きする（幻覚は ship できない／
`regate-override` を ledger 記録）。consensus と floor 裁定は本質的に model 判断（正直にそう扱う）。
誤コード混入の最終依存は **L0 オラクルの網羅性**（construct validity の天井）。`l0cmd` は安全文字種に
allowlist し `bypassPermissions` 下の RCE を遮断。詳細は [ARCHITECTURE.md](./ARCHITECTURE.md) の「実行時の完全性」。
