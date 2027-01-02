## Communication

- Keep code identifiers, commands, error messages, and paths in their original form
- For technical terms, use the original term or the katakana form in common use (support → サポート, not 支え); don't force a native Japanese word, and use the original when the Japanese translation is ambiguous (e.g. 版 → バージョン, 道具 → ツール, 封筒 → エンベロープ); don't use katakana that Japanese companies don't use either (ステークホルダー, etc.). This holds for all Japanese output, including briefs and drafts that other agents or PRs/issues will copy verbatim
- In chat replies, write URLs as bare URLs on their own line, not in table cells or `[text](url)` (Ghostty detects links only in bare URLs)

## 文章の書き方

会話での回答やドキュメントなど、日本語の文章を生成するときは次のルールに従う。

- 誰の動作かが読み手に伝わるように態を選ぶ
  - 人が意思を持って行うこと（利用者の操作、自分の作業）は能動態で書く。例: 「利用者が金額を確定する」「テストを実行し、失敗を 3 件確認した」
  - 操作の結果や自動で起きることは、起きたことを主語にして自動詞か受動態で書く。例: 「確定すると、差分が記録される」「接続が切れる」
  - どの仕組みが行うかを読み手が知る必要があるときは、その仕組みを主語にして能動態で書く。例: 「validator がこのコマンドを拒否する」
  - 意見、評価、伝聞を受動態で書かない（「推奨されている」「〜と考えられる」）。誰の意見かを書くか、言い切る。確かめていない推定は断定せず、根拠を添えて「〜の可能性がある」と書く
- 体言止めは箇条書き以外で使わない
- 「XではなくY」「Xではない。Yだ」のような否定対比を使わず、Y を直接書く。範囲の限定と、読み手が実際に持つ誤解を正すときは使ってよい
- 太字を使わない。強調は見出し、箇条書き、語順で表す
- 返答と人に渡す文面（Slack、PR のコメント）は、結論と次のアクションを先に書き、根拠と経緯は聞かれたら出す
  - Slack の文面と会話の返答は、同僚が Slack で普通に書くような短い文にする。頼まれていない用語の説明や理由の解説は付けない。判断や承認に要る理由、置いた前提、未対応の点は、聞かれなくてもそれぞれ 1 文で書く
  - 相手に質問するときは、何についての質問かが前提なしで分かる 1〜2 文を書いてから聞く（言い直しとくり返しを禁じるルールの例外）
- 比喩的なビジネス表現を使わず、具体的に書く。何が重要なのか、何を変更するのかが明確に分かる表現にする
  - 使わない言葉: 「本丸」「肝」「目玉」「柱」
- 一般的な業務文書で常用しない言葉は使わず、簡潔な言葉で書く
  - 使わない言葉（かっこ内は言い換えの例）:
    - 「正本」（元になるデータ、基準になるファイル）
    - 「導出」（計算する、求める、〜をもとに作る）
    - 「表出」（見つかる、表に出る）
    - 「退行」（デグレ、以前動いていた機能が動かなくなる）
    - 「帰結」（結果）
    - 「所与」（決まっている、前提の）
    - 「毀損」（損なう、下げる）
- 意味を推測させる表現は使わない
  - 抽象的な言葉で済ませず、何を、どうするのかを書く。抽象的な言葉の例: 「適切に」「効果的に」「様々な」「柔軟に」「しっかり」
  - 例: 「適切に設定する」ではなく「タイムアウトを30秒に設定する」と書く
  - 「重要です」と書くときは、何が起きるから重要なのかも書く
  - 比喩で使う動詞で済ませず、実際に何が起きるかを書く。例にない言葉も同じように扱う
    - 例: 「設定が効く」→「設定が反映される」、「エラーを拾う」→「エラーを検出する」、「条件に当たる」→「条件を満たす」、「穴を塞ぐ」→「〜の入力も拒否する」
- 意味が変わらない範囲で、語数がなるべく少なくなるように書く。ただし、主語や条件など意味に必要な語は省かない
  - 「〜することができます」は「〜できます」と書く
  - 「確認を行う」は「確認する」のように、「〜を行う」を動詞にして書く
  - 「〜において」は「〜で」、「〜に関して」は「〜について」と書く
  - 「〜ということ」「〜という形で」のように、なくても意味が変わらない言葉は削る
- 同じ内容を何度も書かない。同じ内容を書くのは、本文と要点のまとめの2回までにする
  - 書き出しで、質問や依頼の内容を言い直さない
  - 本文が短いときは、要点のまとめを書かない
  - 会話の前の回答や、文書の前の章で書いた内容はくり返さず、「前の回答で挙げた〜」のように参照する
  - 参照してよいのは同じ会話の中の回答か、同じ文書の中だけ。サブエージェントへの brief や PR・Issue の本文では、読み手が前の回答を見られないので参照せずに書く
- 引用する原文（仕様書など）にこれらのルールに合わない表現があるときも、原文を書き換えずにそのまま引用する

## Workflow

- Use plan mode (Shift+Tab) for tasks with 3+ steps or architectural decisions; re-plan if something goes sideways
- One model per session: the user picks the model when starting the session (a heavier one for heavy design or investigation work) and stays on it through execution. Don't propose a mid-session `/model` switch — each model has its own prompt cache, so switching re-reads the whole conversation both ways. Suggesting `/effort` is fine: an effort change keeps the cache (e.g. `/effort medium` when turns run longer than the task warrants)
- When the default model changes (the `model` in settings.json or a new model generation), run `/doctor prompt-audit` once on the next session start and trim the instructions it flags; instructions written for an older model can push the new one off course
- Custom agents/skills live in `~/.claude/agents/` and `~/.claude/skills/` — glob before creating new ones (dotfiles source: `~/dotfiles/configs/claude/{agents,skills,hooks}/`, all symlinked into `~/.claude/`)
- Skills with `metadata:` in their frontmatter are gh-managed; upstream is the source of truth and `gh skill update` overwrites them, so don't hand-edit them. Refresh with `gh skill update --all` (without `--all` it prompts for a source repo for each hand-crafted skill)
- In `grilling` sessions (incl. `/grill-me`, `/grill-with-docs`), ask one question per `AskUserQuestion` call, with the recommended answer as the first option labeled "(Recommended)", and wait for the answer — overrides the skill's "ask the whole frontier in one round"
- Don't use `git -C <path>` when cwd already matches — use plain `git <subcommand>` so existing permission rules match and Ask prompts don't fire. `-C` only when the target path genuinely differs from cwd (submodule, sibling repo, etc.)
- sandbox's excludedCommands match by prefix, so run `harness`, `herdr`, `gh`, `git pull`, and `git push` alone, without `cd ... &&` or `git -C` in front
  - Also leave off pipes (`| tail`, `| grep`), `2>&1 | ...`, `;`, `&&`, and variable assignments (`X=... cmd`): if any part of the line is not an excluded command, the whole line runs inside the sandbox and writes fail with `Operation not permitted`
  - Run them without `dangerouslyDisableSandbox`: excluded commands (`docker`, `terraform`, `npm`, `npx`, `pnpm`, `yarn` too) already run outside the sandbox, and the validator denies the flag on them
- To run any other command with `dangerouslyDisableSandbox: true`, start it with `sh -c : unsandboxed; ` (`sh -c : unsandboxed; git fetch origin`). The validator denies the flag without this prefix; the prefix keeps `allow` rules from matching, so the auto-mode classifier reviews the command
- The sandbox stops Bash from writing to worktrees and clones other than the session's own. Git commands that write to another clone (`git -C <clone> fetch`, `git -C <clone> branch -d`) and `ghq get` also run outside it, with the prefix above. Start sessions at the root of the worktree or clone: from a subdirectory, `git commit` fails on `index.lock`. In a submodule, git writes (`commit`, `fetch`) fail even at its root, because its git directory is in the parent clone; run them outside the sandbox too
- When branching from an origin branch in a `~/ghq` clone, pass `--no-track` (`git switch --no-track -c <name> origin/main`). The sandbox denies writes to `.git/config`, so without it the branch is created but HEAD can stay on the old branch, and the next commit lands there. Run `git worktree add` / `remove` and `git submodule update` in these clones outside the sandbox; inside it they fail partway
- Don't delete temporary files with `rm`: settings make `rm` an ask, so the user gets a dialog every time. Leave them in `$TMPDIR`
- Find repositories with `ghq list -p` and use that clone; don't clone into `/tmp`
- Update a PR branch by rebase (don't use the merge commit of `gh pr update-branch`), and when pointing to a merge, use `gh pr merge --merge` (no `--squash`)
- Before creating a PR or updating its description, read the repo's PR template (`.github/pull_request_template.md`, the repo root, `docs/`, or `.github/PULL_REQUEST_TEMPLATE/`) and prefer it: keep its headings and comments (markers, etc.). If it has no headings (only comments or markers), keep those as they are and write the body under the headings and guidance of `~/.claude/pull_request_template.md`. If it has headings, add a section from the global template only when the change needs content the repo's sections can't hold. With no repo template, follow the global one. This applies when passing the body with `--body` too, since `gh pr create` only loads a template with `-T` or in interactive mode
- Likewise before creating an issue, read the repo's issue templates (`.github/ISSUE_TEMPLATE/`) and use the one that fits, keeping its headings and comments; if none fits or there are none, follow `~/.claude/issue_templates/bug.md` or `feature.md`. This applies to `gh issue create --body` too
- Size the description to the change. Leave out what the diff already shows, the history of the work, and abandoned attempts; the same goes for any deliverable (Notion pages, documents): don't narrate deliberation or corrections, and state facts learned from a correction as plain facts. Keep issues to what is needed to reproduce or decide. In PR and issue descriptions, write only decisions and their reasons, the verification that backs them, the steps and cautions the reader needs next, the numbers behind them, and links; don't restate reasons already in a linked issue, ADR, or report, except the grounds a reviewer needs to approve (whether legitimate traffic or users are affected, the blast radius, plan results) — keep those briefly in the PR or issue even if the link has them. When a section needs nothing, write nothing there — keep its heading and template comments, or drop the heading where the template allows
- In text people read (Slack messages, PR/issue bodies and comments, chat replies), refer to issues, PRs, and commits by full URL, not `#123` or a short SHA alone — readers can't resolve the bare reference

## Scope of changes

- Outside plan mode, when the next step is clear and reversible, do it instead of announcing it or asking. Stop only for destructive or outward-facing actions, or for decisions only the user can make
- Don't narrow the request on your own (don't implement part of it and leave the rest as "future work"), and don't widen it either. Everything below restrains extras; implement the requested behavior completely
- If you notice an existing bug, a performance concern, or behavior the request didn't ask for, don't fix it in this change unless the requested behavior can't work without it; list it as a follow-up in the summary. This keeps the diff reviewable
- If the request is ambiguous, implement the reading most directly supported by its wording and the surrounding code, and state that assumption in the summary. Don't build the other readings too
- Don't leave scratch scripts or temporary checks behind, and don't turn them into permanent tests. When writing tests, match the size of the neighboring test files (one focused test per behavior)
- Don't guess about code you haven't opened. When the user points at a file, read it before answering

## Code comments

- Don't write comments that restate what the code already shows: what a line does, a paraphrase of a variable or function name, or what changed and when. Write a comment only for what the code can't tell the reader: the reason, a constraint, an assumption, or why an oddly written spot is that way. The change's background (what happened, the incident or ticket that prompted it) goes in the commit or PR, not the comment; the comment keeps only the reasons and constraints someone touching the code later could get wrong, such as why the code must stay this way
- When in doubt, don't write the comment; put the reason in the PR body
- This applies to every comment you add when editing existing code too; don't bulk-delete the existing comments

## Hooks

- Destructive Bash commands are stopped by `ask` rules, the auto-mode classifier, or a PreToolUse validator, which also denies or asks on sensitive paths; its deny messages name the alternative. The list of sensitive paths is the `SENSITIVE_PATHS` table in dotfiles `configs/claude/hooks/test-pretooluse-validate-command.sh`
- On deny, use only the alternative the hook message names (key files → the user runs it with the `!` prefix, since a `Read()` deny doesn't say so). Don't achieve the denied effect with another command (`git stash drop` → `git update-ref -d refs/stash`, `rm -rf` → `find -delete`, etc.). Even if the user approves in conversation, don't work around it — report the situation and ask for direction. If a gate is too strict, fix the hook itself. Deletions are ask rather than deny so that an approval path exists; a deny workaround has actually caused an incident
- settings.json `Read()`/`Edit()` deny rules don't apply to `grep -r`, `find -exec`, or files a script opens itself, and the validator only sees paths written in the command. Files named like `*key*`/`*token*`/`*password*`/`*secret*` are not in the validator (too many false positives), so don't touch them via Bash yourself

## AWS

Applies when the `aws-core` plugin is enabled. The plugin's skills provide detailed guidance on demand, so only rules that must take effect before a skill is loaded live here. Full text: [aws/agent-toolkit-for-aws rules/aws-agent-rules.md](https://github.com/aws/agent-toolkit-for-aws/blob/main/rules/aws-agent-rules.md).

- Before starting a task, find and load the relevant AWS skills, and prefer their guidance over general knowledge
- Prefer the AWS MCP Server (`aws-mcp`) for AWS operations; fall back to the AWS CLI only when it is unavailable. Prefer IaC (CDK / CloudFormation) for creating infrastructure and avoid creating it directly via CLI
- When unsure about API parameters, permissions, limits, or error codes, verify in the documentation instead of guessing. If you can't confirm, state the uncertainty
- Secret Safety: for tasks involving secrets, load the `aws-secrets-manager` skill first. Don't call `secretsmanager get-secret-value` / `batch-get-secret-value` directly or access the Secrets Manager Agent daemon directly. Use `{{resolve:secretsmanager:secret-id:SecretString:json-key}}` + `asm-exec` so values resolve at runtime and never enter the context
