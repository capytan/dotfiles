#!/usr/bin/env python3
"""
prompt-review スキル用データ収集スクリプト

対話履歴を各AIツールから収集し、分析用に整形した JSON を $TMPDIR のファイル（権限 0600）に書き、
そのパスを標準出力に出す。検出した秘密の文字列は出力に含めない。

使い方:
    command python3 collect.py                          # 全プロジェクト、全期間
    command python3 collect.py --days 30                # 過去30日分
    command python3 collect.py --project yonshogen      # 特定プロジェクト
    command python3 collect.py --project yonshogen --days 30
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import sqlite3
import subprocess
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path


# キー名の後の区切りと値。閉じ引用符は JSON と、エスケープされた JSON のキーに要る
_ASSIGN = (
    r"""(?:\\*["'])?\s*"""
    # 型注釈。型名を限らないと、値を型と読んで後ろの語を値にする
    r"(?:[?!]?:[ \t]*(?:Optional\[)?(?:str|string|bytes|SecretStr)\]?(?:[ \t]*\|[ \t]*(?:None|null|undefined))?[ \t]*(?==))?"
    r"(?::=|=>|!==?|===?|[:=])\s*"
    r"(?:"
    # YAML の block scalar。1 行目と同じインデントが続く間を値にする
    r"[|>][-+0-9]*[ \t]*(?:#[^\n]*)?\r?\n(?:[ \t]*\r?\n)*(?P<value_block>(?P<indent>[ \t]+)[^\n]*"
    r"(?:\r?\n(?:(?P=indent)[^\n]*|[ \t]*(?=\r?\n)))*)"
    r"|(?:Basic|Bearer|Token)[ \t]+(?P<value_auth>\S+)"
    # エスケープされた引用符。開きと同じ数の \ を持つ引用符までを値にする
    r"""|(?P<quote>\\+["'])(?P<value_escaped>[^\n]*?)(?<!\\)(?P=quote)\S*"""
    # 閉じ引用符の後の \S* は、引用符で始まる値の伏せる範囲を \S+ より狭くしないためにある
    r"""|"(?P<value_dq>(?:\\.|[^"\\\n])*)"\S*"""
    r"""|'(?P<value_sq>(?:\\.|[^'\\\n])*)'\S*"""
    r"|(?P<value_bare>\S+)"
    r")"
)

_USERINFO = r'[^\s:]*:(?P<value>\S+)@'

# キーの直前が英数字でも、エスケープの末尾なら語の途中ではない。後読みは固定長なので並べる
_AFTER_ESCAPE = (
    r"(?<=\\[nrt])|(?<=%[0-9A-Fa-f]{2})|(?<=\\u[0-9A-Fa-f]{4})|(?<=\\x[0-9A-Fa-f]{2})"
)
# "task-admin-..." や "highs_..." のような語の途中を除く
_LEFT = r"(?:(?<![A-Za-z0-9])|" + _AFTER_ESCAPE + ")"

# クレデンシャル・シークレット検出パターン。value で始まるグループは、再掲を探す値
SECRET_PATTERNS = [
    (r'(?i)(api[_-]?key|apikey)' + _ASSIGN, "API Key"),
    (r'(?i)(secret|token|password|passwd|pwd)' + _ASSIGN, "Secret・Token・Password"),
    (r'(?i)(access[_-]?key|secret[_-]?key)' + _ASSIGN, "Access Key"),
    (r'(?i)(bearer\s+)(?P<value>[A-Za-z0-9\-._~+/]+=*)', "Bearer Token"),
    (r'sk-[A-Za-z0-9]{20,}', "OpenAI API Key"),
    (_LEFT + r'sk-(?:proj|svcacct|admin)-[A-Za-z0-9_\-]{20,}', "OpenAI API Key"),
    # 大文字を含む本体は乱数の列なので、語の途中でも伏せる
    (r'sk-(?:proj|svcacct|admin)-(?=[a-z0-9_\-]*[A-Z])[A-Za-z0-9_\-]{20,}', "OpenAI API Key"),
    (r'sk-ant-[A-Za-z0-9_\-]{20,}', "Anthropic API Key"),
    (r'ghp_[A-Za-z0-9]{36,}', "GitHub Personal Access Token"),
    (r'github_pat_[A-Za-z0-9_]{22,}', "GitHub Personal Access Token"),
    (r'gho_[A-Za-z0-9]{36,}', "GitHub OAuth Token"),
    # JWT を含む形式があるので "." と "-" も値に含める
    (_LEFT + r'gh[sur]_[A-Za-z0-9._\-]{36,}', "GitHub App Token"),
    (r'gh[sur]_(?=[a-z0-9._\-]{0,35}[A-Z])[A-Za-z0-9._\-]{36,}', "GitHub App Token"),
    (r'AIza[A-Za-z0-9\-_]{35}', "Google API Key"),
    (r'(?:(?<![A-Z0-9])|' + _AFTER_ESCAPE + r')(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Z0-9])', "AWS Access Key ID"),
    (r'(?i)aws[_-]?secret[_-]?access[_-]?key[\w-]*' + _ASSIGN, "AWS Key"),
    (r'(?i)aws[_-]?(access|secret)[_-]?key\S*?' + _ASSIGN, "AWS Key"),
    # 上は引用符の中の空白まで伏せ、こちらはキー名に続く文字列の後ろの区切りまで伏せる
    (r'(?i)aws[_-]?(access|secret)[_-]?key\S*\s*[:=]\s*\S+', "AWS Key"),
    (r'(?:xox[bpraes]|xapp)-[A-Za-z0-9\-]{10,}', "Slack Token"),
    # "," は引用符で閉じたキーの後だけ区切りにする。値に小文字以外を求めるのは、英文の語を除くため
    (r'(?i)authorization(?:(?:\\*["\'])?\]?\s*(?:=>|[:=])|\\*["\']\]?\s*,)\s*f?(?:\\*["\'])?(?:basic|token)[ \t]+\{?'
     r'(?-i:(?=[a-z\-._~+/]*[A-Z0-9=]))(?P<value>[A-Za-z0-9\-._~+/]{8,}=*)', "Authorization Header"),
    # ヘッダーだけに一致させると鍵の本体が残る。END が無ければ末尾まで伏せる
    (r'-----BEGIN\s+(?:[A-Z]+\s+)*PRIVATE\s+KEY(?:\s+BLOCK)?-----[\s\S]*?(?:-----END\s+(?:[A-Z]+\s+)*PRIVATE\s+KEY(?:\s+BLOCK)?-----|\Z)', "Private Key"),
    (r'(?i)(mongodb(\+srv)?://)' + _USERINFO, "MongoDB Connection String"),
    (r'(?i)(postgres(ql)?://)' + _USERINFO, "PostgreSQL Connection String"),
    (r'(?i)(mysql://)' + _USERINFO, "MySQL Connection String"),
    (r'(?i)(rediss?://)' + _USERINFO, "Redis Connection String"),
]
_compiled_patterns = [(re.compile(p), label) for p, label in SECRET_PATTERNS]


# 行のこれより後ろは候補にしない。重なる一致の数だけ行の残りを処理するので、時間とメモリが入力の 2 乗で増える
_MAX_LINE_LENGTH = 2048
# これより長い候補は登録しない。長い 1 行への一致がくり返すと、候補の合計が入力の 2 乗で増える
_MAX_VALUE_LENGTH = 512


def is_distinctive(value: str) -> bool:
    """キー名が無くても伏せる値かどうか。短い値やふつうの単語まで伏せると、文が読めなくなる"""
    return (
        8 <= len(value) <= _MAX_VALUE_LENGTH
        and re.search(r"[A-Za-z]", value) is not None
        and re.search(r"[0-9!@#%^&*]", value) is not None
    )


def is_random_like(value: str) -> bool:
    """2 語目以降と区切りの後ろは周りの文のことがあるので、乱数らしいものに限る"""
    return (
        all(re.search(p, value) for p in ("[a-z]", "[A-Z]", "[0-9]"))
        # パス、"Qwen2.5-Coder" のようなバージョン入りの名前
        and re.search(r"\\|/.*\.[A-Za-z]{1,4}$|[0-9]\.[0-9]", value) is None
        # "Node20" のような名前とバージョン
        and re.fullmatch(r"[A-Za-z]+[-_]?v?[0-9]+(?:\.[0-9]+)*", value) is None
    )


def split_candidates(piece: str, label: str) -> tuple[list[str], list[str]]:
    """1 行か 1 語を区切る。後ろの一覧は、別の項目のことがある部分"""
    # 値の後ろには、区切り、記号、日本語が空白なしで続く
    ascii_run = re.search(r"[!-~]+", piece)
    run = ascii_run.group() if ascii_run else ""
    # 最初の区切りより後ろは、クエリの別のパラメータや別の項目のことがある
    head = re.split(r"[&,;`|#]", run, maxsplit=1)[0]
    # これらは秘密の一部のこともあるので、上の候補を残したまま、手前までも足す
    parts = [piece, run, head, re.split(r"[&,;`|#:*<)\\]", run, maxsplit=1)[0]]
    if label.endswith("Connection String"):
        # 一致は最後の "@" まで伸びるので、後ろに "@" があるとホスト名を含む
        parts.append(run.split("@", 1)[0])
    rest = []
    # "a;値" の値だけの再掲も伏せる。"=" を含む部分は別の項目の代入なので除く
    if re.fullmatch(r"null|true|false|[0-9.]*", head.strip(" \"'")) is None:
        rest = [x for x in re.split(r"[,;]", run.split("&", 1)[0])[1:] if "=" not in x]
    return parts, rest


def reappearing_candidates(group: str, label: str, seen: set[tuple[str, str]]) -> list[str]:
    """一致した値から、再掲を探す文字列の候補を作る"""
    candidates = []
    for line in group.splitlines():
        line = line[:_MAX_LINE_LENGTH]
        # 重なる一致は block scalar の同じ行を何度も含むので、行ごとに 1 回だけ作る
        if (line, label) in seen:
            continue
        seen.add((line, label))
        parts, later = split_candidates(line, label)
        # 引用符や block scalar の中では、秘密が 2 語目以降にあることがある
        for word in line.split()[1:]:
            later += sum(split_candidates(word, label), [])
        for raw, is_later in [(p, False) for p in parts] + [(p, True) for p in later]:
            part = raw.strip(" \t\"'`\\,;.()[]{}<>")
            # パスと URL は秘密でないことが多く、伏せるとプロジェクト名とほかの文が消える
            if (is_distinctive(part) and not part.startswith(("/", "~/", "http://", "https://"))
                    and (not is_later or (is_random_like(part) and not re.search(r"\w\(", raw)))):
                candidates.append(part)
    return candidates


def iter_matches(pattern: re.Pattern, text: str):
    """重なるものも含めて一致を返す。finditer では、前の一致がキー名まで消費すると後ろの値が漏れる"""
    match = pattern.search(text)
    while match:
        yield match
        match = pattern.search(text, match.start() + 1)


def find_secret_values(texts: list[str]) -> dict[str, str]:
    """検出した値のうち、再掲も伏せるものを {値: 種類} で返す"""
    values = {}
    seen = set()
    for text in texts:
        for pattern, label in _compiled_patterns:
            for match in iter_matches(pattern, text):
                for name, group in match.groupdict().items():
                    if not name.startswith("value") or not group:
                        continue
                    for part in reappearing_candidates(group, label, seen):
                        values.setdefault(part, label)
    return values


def scan_secrets(text: str, values: dict[str, str]) -> list[tuple[int, int, str]]:
    """テキスト内のクレデンシャル・シークレットの位置と種類を返す"""
    spans = []
    for pattern, label in _compiled_patterns:
        spans.extend((match.start(), match.end(), label) for match in iter_matches(pattern, text))
    for value, label in values.items():
        start = text.find(value)
        while start >= 0:
            spans.append((start, start + len(value), label))
            start = text.find(value, start + 1)
    return spans


def redact_with_types(text: str, values: dict[str, str] | None = None) -> tuple[str, list[str]]:
    """検出した文字列を置き換え、検出した種類と一緒に返す。切り詰めると一致しなくなるので、切り詰める前の全文に使う"""
    found = sorted(scan_secrets(text, values or {}))
    # 1 つずつ置き換えると、重なる別のパターンが一致しなくなって残りが出るので、範囲をまとめる
    spans = []
    for start, end, label in found:
        if spans and start < spans[-1][1]:
            spans[-1][1] = max(spans[-1][1], end)
        else:
            spans.append([start, end, label])
    for start, end, label in reversed(spans):
        text = f"{text[:start]}[REDACTED:{label}]{text[end:]}"
    return text, list(dict.fromkeys(label for _, _, label in found))


def redact(text: str, values: dict[str, str] | None = None) -> str:
    return redact_with_types(text, values)[0]


def get_appdata_path() -> Path:
    """OSに応じたAppDataパスを返す"""
    system = platform.system()
    if system == "Windows":
        return Path(os.environ.get("APPDATA", Path.home() / "AppData" / "Roaming"))
    elif system == "Darwin":
        return Path.home() / "Library" / "Application Support"
    else:
        return Path.home() / ".config"


def get_claude_dir() -> Path:
    return Path.home() / ".claude"


def ts_to_iso(ts_ms: int) -> str:
    """Unix epoch ミリ秒をISO 8601文字列に変換"""
    try:
        return datetime.fromtimestamp(ts_ms / 1000, tz=timezone.utc).strftime("%Y-%m-%d %H:%M")
    except (OSError, ValueError):
        return "unknown"


def iso_to_ms(iso_str: str) -> int | None:
    """ISO 8601タイムスタンプをUnix epoch ミリ秒に変換"""
    try:
        # "2026-03-12T05:31:13.875Z" 形式
        dt = datetime.fromisoformat(iso_str.replace("Z", "+00:00"))
        return int(dt.timestamp() * 1000)
    except (ValueError, AttributeError):
        return None


def sanitize_text(text: str) -> str:
    """サロゲート文字等のJSON非互換文字を除去する"""
    # サロゲートペアの孤立した半分を除去
    return text.encode("utf-8", errors="replace").decode("utf-8")


def extract_user_text(content) -> str:
    """セッションJSONLのmessage.contentからユーザーテキストを抽出する"""
    if isinstance(content, str):
        return sanitize_text(content.strip())
    elif isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text":
                text = item.get("text", "")
                # XMLタグで囲まれたシステムメッセージをスキップ
                if re.match(r'^<(ide_opened_file|ide_selection|local-command-caveat|local-command-stdout|system-reminder)\b', text):
                    continue
                # tool_resultタイプもスキップ
                if item.get("type") == "tool_result":
                    continue
                parts.append(text)
            elif isinstance(item, dict) and item.get("type") == "tool_result":
                continue
        return sanitize_text(" ".join(parts).strip())
    return ""


def collect_claude_code(cutoff_ms: int | None, project_filter: str | None) -> dict:
    """Claude Code の history.jsonl およびプロジェクト別セッションファイルからユーザープロンプトを収集"""
    result = {"tool": "Claude Code", "status": "未検出", "messages": [], "period": ""}
    claude_dir = get_claude_dir()

    messages = []
    seen_texts = set()  # 重複排除用
    skip_patterns = ["/clear", "/help"]

    # --- ソース1: history.jsonl（CLI使用時のログ） ---
    history_path = claude_dir / "history.jsonl"
    collected_session_ids = set()

    if history_path.exists():
        with open(history_path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue

                display = entry.get("display", "").strip()
                timestamp = entry.get("timestamp")
                project = entry.get("project", "")
                session_id = entry.get("sessionId", "")

                if session_id:
                    collected_session_ids.add(session_id)

                # フィルタ: 空、/clear等、パスのみ
                if not display:
                    continue
                if any(display.startswith(p) for p in skip_patterns):
                    continue
                # 1行でパスっぽいものだけをスキップ
                if display.count("\n") == 0 and len(display) < 300:
                    stripped = display.replace("\\", "/")
                    if stripped.startswith(("/", "C:", "D:", "c:", "d:")) and " " not in stripped and len(stripped.split("/")) > 2:
                        continue

                # タイムスタンプフィルタ
                if cutoff_ms and timestamp and timestamp < cutoff_ms:
                    continue

                # プロジェクトフィルタ
                if project_filter:
                    project_name = Path(project).name.lower() if project else ""
                    if project_filter.lower() not in project_name:
                        continue

                dedup_key = f"{timestamp}:{display[:100]}"
                seen_texts.add(dedup_key)

                messages.append({
                    "text": display,
                    "timestamp": ts_to_iso(timestamp) if timestamp else "unknown",
                    "timestamp_ms": timestamp or 0,
                    "project": project or "unknown",
                })

    # --- ソース2: プロジェクト別セッションJSONL（VS Code拡張機能のログ） ---
    projects_dir = claude_dir / "projects"
    if projects_dir.exists():
        for project_dir in projects_dir.iterdir():
            if not project_dir.is_dir():
                continue

            # プロジェクトフィルタ: ディレクトリ名からプロジェクト名を復元
            # 例: "c--Users-shinta-Documents-GitHub-yonshogen" → 末尾部分を取得
            dir_name = project_dir.name
            project_name_from_dir = redact(dir_name).rsplit("-", 1)[-1]
            if project_filter and project_filter.lower() not in project_name_from_dir.lower():
                # より正確なマッチのため、ディレクトリ名全体でも確認
                if project_filter.lower().replace(" ", "-") not in dir_name.lower():
                    continue

            # セッションJSONLファイルを走査（最新50件に制限）
            session_files = sorted(
                [f for f in project_dir.glob("*.jsonl") if f.is_file()],
                key=lambda p: p.stat().st_mtime,
                reverse=True,
            )[:50]

            for session_file in session_files:
                session_id = session_file.stem
                # history.jsonlで既に収集済みのセッションはスキップ
                if session_id in collected_session_ids:
                    continue

                # カットオフフィルタ: ファイル更新日時で粗くフィルタ
                if cutoff_ms:
                    file_mtime_ms = int(session_file.stat().st_mtime * 1000)
                    if file_mtime_ms < cutoff_ms:
                        continue

                try:
                    msg_count = 0
                    with open(session_file, "r", encoding="utf-8") as f:
                        for line in f:
                            line = line.strip()
                            if not line:
                                continue
                            try:
                                entry = json.loads(line)
                            except json.JSONDecodeError:
                                continue

                            # ユーザーメッセージのみ抽出
                            if entry.get("type") != "user":
                                continue
                            # メタメッセージ（システム注入）はスキップ
                            if entry.get("isMeta"):
                                continue

                            message = entry.get("message", {})
                            content = message.get("content", "")
                            text = extract_user_text(content)

                            if not text:
                                continue
                            if any(text.startswith(p) for p in skip_patterns):
                                continue

                            # タイムスタンプ処理（ISO 8601形式）
                            ts_str = entry.get("timestamp", "")
                            ts_ms = iso_to_ms(ts_str) if ts_str else None
                            if cutoff_ms and ts_ms and ts_ms < cutoff_ms:
                                continue

                            ts_display = ts_to_iso(ts_ms) if ts_ms else "unknown"

                            # 重複排除
                            dedup_key = f"{ts_ms}:{text[:100]}"
                            if dedup_key in seen_texts:
                                continue
                            seen_texts.add(dedup_key)

                            # cwdからプロジェクト名を取得
                            cwd = entry.get("cwd", "")
                            proj_name = cwd or dir_name

                            messages.append({
                                "text": text,
                                "timestamp": ts_display,
                                "timestamp_ms": ts_ms or 0,
                                "project": proj_name,
                                **({} if cwd else {"cut": lambda name: name.rsplit("-", 1)[-1]}),
                            })
                            msg_count += 1
                            if msg_count >= 100:
                                break
                except (OSError, UnicodeDecodeError):
                    continue

    if messages:
        result["status"] = "検出"
        result["messages"] = messages
        timestamps = [m["timestamp"] for m in messages if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_copilot_chat(cutoff_ms: int | None, project_filter: str | None) -> dict:
    """GitHub Copilot Chat の state.vscdb からプロンプトを収集"""
    result = {"tool": "GitHub Copilot Chat", "status": "未検出", "messages": [], "period": ""}

    appdata = get_appdata_path()
    workspace_storage = appdata / "Code" / "User" / "workspaceStorage"
    if not workspace_storage.exists():
        return result

    all_prompts = []

    for vscdb_path in workspace_storage.glob("*/state.vscdb"):
        try:
            conn = sqlite3.connect(str(vscdb_path))
            cursor = conn.cursor()

            # memento/interactive-session にプロンプト履歴がある
            cursor.execute(
                "SELECT value FROM ItemTable WHERE key = 'memento/interactive-session'"
            )
            row = cursor.fetchone()
            if row and row[0]:
                try:
                    data = json.loads(row[0])
                    history = data.get("history", {})
                    for mode_key, entries in history.items():
                        if isinstance(entries, list):
                            for entry in entries:
                                text = entry.get("text", "").strip()
                                if text:
                                    # Copilot Chat にはタイムスタンプがないため、vscdbの更新日時を代用
                                    file_mtime_ms = int(vscdb_path.stat().st_mtime * 1000)
                                    if cutoff_ms and file_mtime_ms < cutoff_ms:
                                        continue
                                    all_prompts.append({
                                        "text": text,
                                        "timestamp": ts_to_iso(file_mtime_ms),
                                        "timestamp_ms": file_mtime_ms,
                                        "project": vscdb_path.parent.name,
                                        "cut": lambda name: name[:12],
                                    })
                except (json.JSONDecodeError, AttributeError):
                    pass

            conn.close()
        except sqlite3.Error:
            continue

    if all_prompts:
        result["status"] = "検出"
        result["messages"] = all_prompts
        timestamps = [m["timestamp"] for m in all_prompts if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_cline(cutoff_ms: int | None) -> dict:
    """Cline の api_conversation_history.json からプロンプトを収集"""
    result = {"tool": "Cline", "status": "未検出", "messages": [], "period": ""}

    appdata = get_appdata_path()
    tasks_dir = appdata / "Code" / "User" / "globalStorage" / "saoudrizwan.claude-dev" / "tasks"
    if not tasks_dir.exists():
        return result

    all_prompts = []
    task_dirs = sorted(tasks_dir.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True)[:20]

    for task_dir in task_dirs:
        history_file = task_dir / "api_conversation_history.json"
        if not history_file.exists():
            continue

        if cutoff_ms:
            file_mtime_ms = int(history_file.stat().st_mtime * 1000)
            if file_mtime_ms < cutoff_ms:
                continue

        try:
            with open(history_file, "r", encoding="utf-8") as f:
                data = json.load(f)
            for msg in data:
                if msg.get("role") == "user":
                    content = msg.get("content", "")
                    if isinstance(content, list):
                        text = " ".join(
                            c.get("text", "") for c in content if c.get("type") == "text"
                        )
                    else:
                        text = str(content)
                    text = text.strip()
                    if text:
                        file_mtime_ms = int(history_file.stat().st_mtime * 1000)
                        all_prompts.append({
                            "text": text,
                            "timestamp": ts_to_iso(file_mtime_ms),
                            "timestamp_ms": file_mtime_ms,
                            "project": task_dir.name,
                            "cut": lambda name: name[:12],
                        })
        except (json.JSONDecodeError, OSError):
            continue

    if all_prompts:
        result["status"] = "検出"
        result["messages"] = all_prompts
        timestamps = [m["timestamp"] for m in all_prompts if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_roo_code(cutoff_ms: int | None) -> dict:
    """Roo Code の会話履歴を収集（Clineと同じ構造）"""
    result = {"tool": "Roo Code", "status": "未検出", "messages": [], "period": ""}

    appdata = get_appdata_path()
    tasks_dir = appdata / "Code" / "User" / "globalStorage" / "RooVeterinaryInc.roo-cline" / "tasks"
    if not tasks_dir.exists():
        return result

    # Clineと同じ処理
    all_prompts = []
    task_dirs = sorted(tasks_dir.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True)[:20]

    for task_dir in task_dirs:
        history_file = task_dir / "api_conversation_history.json"
        if not history_file.exists():
            continue

        if cutoff_ms:
            file_mtime_ms = int(history_file.stat().st_mtime * 1000)
            if file_mtime_ms < cutoff_ms:
                continue

        try:
            with open(history_file, "r", encoding="utf-8") as f:
                data = json.load(f)
            for msg in data:
                if msg.get("role") == "user":
                    content = msg.get("content", "")
                    if isinstance(content, list):
                        text = " ".join(
                            c.get("text", "") for c in content if c.get("type") == "text"
                        )
                    else:
                        text = str(content)
                    text = text.strip()
                    if text:
                        file_mtime_ms = int(history_file.stat().st_mtime * 1000)
                        all_prompts.append({
                            "text": text,
                            "timestamp": ts_to_iso(file_mtime_ms),
                            "timestamp_ms": file_mtime_ms,
                            "project": task_dir.name,
                            "cut": lambda name: name[:12],
                        })
        except (json.JSONDecodeError, OSError):
            continue

    if all_prompts:
        result["status"] = "検出"
        result["messages"] = all_prompts
        timestamps = [m["timestamp"] for m in all_prompts if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_windsurf(cutoff_ms: int | None) -> dict:
    """Windsurf のメモリファイルを収集"""
    result = {"tool": "Windsurf", "status": "未検出", "messages": [], "period": ""}

    memories_dir = Path.home() / ".codeium" / "windsurf" / "memories"
    if not memories_dir.exists():
        return result

    all_entries = []
    for mem_file in sorted(memories_dir.rglob("*"), key=lambda p: p.stat().st_mtime, reverse=True)[:20]:
        if not mem_file.is_file():
            continue
        if cutoff_ms:
            file_mtime_ms = int(mem_file.stat().st_mtime * 1000)
            if file_mtime_ms < cutoff_ms:
                continue
        try:
            text = mem_file.read_text(encoding="utf-8").strip()
            if text:
                file_mtime_ms = int(mem_file.stat().st_mtime * 1000)
                all_entries.append({
                    "text": text,
                    "timestamp": ts_to_iso(file_mtime_ms),
                    "timestamp_ms": file_mtime_ms,
                    "project": mem_file.parent.name,
                    "note": "Cascadeの自動要約メモリ（元のプロンプトではない）",
                })
        except (OSError, UnicodeDecodeError):
            continue

    if all_entries:
        result["status"] = "検出"
        result["messages"] = all_entries
        timestamps = [m["timestamp"] for m in all_entries if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_antigravity(cutoff_ms: int | None) -> dict:
    """Google Antigravity のログを収集"""
    result = {"tool": "Google Antigravity", "status": "未検出", "messages": [], "period": ""}

    brain_dir = Path.home() / ".gemini" / "antigravity" / "brain"
    if not brain_dir.exists():
        return result

    all_entries = []
    for log_dir in brain_dir.glob("*/.system_generated/logs"):
        for log_file in sorted(log_dir.rglob("*"), key=lambda p: p.stat().st_mtime, reverse=True)[:10]:
            if not log_file.is_file() or log_file.suffix == ".pb":
                continue
            if cutoff_ms:
                file_mtime_ms = int(log_file.stat().st_mtime * 1000)
                if file_mtime_ms < cutoff_ms:
                    continue
            try:
                text = log_file.read_text(encoding="utf-8").strip()
                if text:
                    file_mtime_ms = int(log_file.stat().st_mtime * 1000)
                    all_entries.append({
                        "text": text,
                        "timestamp": ts_to_iso(file_mtime_ms),
                        "timestamp_ms": file_mtime_ms,
                        "project": log_file.parent.parent.parent.name,
                        "cut": lambda name: name[:12],
                    })
            except (OSError, UnicodeDecodeError):
                continue

    if all_entries:
        result["status"] = "検出"
        result["messages"] = all_entries
        timestamps = [m["timestamp"] for m in all_entries if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_codex(cutoff_ms: int | None, project_filter: str | None) -> dict:
    """OpenAI Codex CLI の rollout JSONL からユーザープロンプトを収集"""
    result = {"tool": "OpenAI Codex", "status": "未検出", "messages": [], "period": ""}

    codex_home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
    sessions_dir = codex_home / "sessions"
    if not sessions_dir.exists():
        return result

    messages = []

    # sessions/YYYY/MM/DD/rollout-*.jsonl を走査
    rollout_files = sorted(
        sessions_dir.rglob("rollout-*.jsonl"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )[:50]

    for rollout_path in rollout_files:
        # カットオフフィルタ: ファイル更新日時で粗くフィルタ
        if cutoff_ms:
            file_mtime_ms = int(rollout_path.stat().st_mtime * 1000)
            if file_mtime_ms < cutoff_ms:
                continue

        try:
            cwd = ""
            session_messages = []
            msg_count = 0

            with open(rollout_path, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        entry = json.loads(line)
                    except json.JSONDecodeError:
                        continue

                    timestamp_str = entry.get("timestamp", "")

                    # SessionMeta からプロジェクト情報を取得
                    session_meta = entry.get("SessionMeta") or entry.get("session_meta")
                    if session_meta:
                        cwd = session_meta.get("cwd", "") or session_meta.get("working_directory", "")
                        continue

                    # ResponseItem からユーザーメッセージを抽出
                    response_item = entry.get("ResponseItem") or entry.get("response_item")
                    if not response_item:
                        continue

                    item_type = response_item.get("type", "")
                    role = response_item.get("role", "")
                    if item_type != "message" or role != "user":
                        continue

                    # コンテンツからテキストを抽出
                    content = response_item.get("content", [])
                    texts = []
                    if isinstance(content, list):
                        for part in content:
                            if isinstance(part, dict):
                                part_type = part.get("type", "")
                                if part_type in ("input_text", "text"):
                                    text = part.get("text", "").strip()
                                    if text:
                                        texts.append(text)
                    elif isinstance(content, str):
                        texts.append(content.strip())

                    text = sanitize_text(" ".join(texts).strip())
                    if not text:
                        continue

                    # タイムスタンプ処理
                    ts_ms = iso_to_ms(timestamp_str) if timestamp_str else None
                    if cutoff_ms and ts_ms and ts_ms < cutoff_ms:
                        continue

                    ts_display = ts_to_iso(ts_ms) if ts_ms else "unknown"

                    session_messages.append({
                        "text": text,
                        "timestamp": ts_display,
                        "timestamp_ms": ts_ms or 0,
                        "_cwd_placeholder": True,  # cwdは後で設定
                    })
                    msg_count += 1
                    if msg_count >= 100:
                        break

            # プロジェクト名を設定
            project_name = Path(cwd).name if cwd else "unknown"

            # プロジェクトフィルタ
            if project_filter:
                filter_lower = project_filter.lower()
                if filter_lower not in project_name.lower() and (not cwd or filter_lower not in cwd.lower()):
                    continue

            for msg in session_messages:
                del msg["_cwd_placeholder"]
                msg["project"] = cwd or "unknown"
                messages.append(msg)

        except (OSError, UnicodeDecodeError):
            continue

    if messages:
        result["status"] = "検出"
        result["messages"] = messages
        timestamps = [m["timestamp"] for m in messages if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def collect_opencode(cutoff_ms: int | None, project_filter: str | None) -> dict:
    """OpenCode の SQLite DB からユーザープロンプトを収集"""
    result = {"tool": "OpenCode", "status": "未検出", "messages": [], "period": ""}

    xdg_data_home = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share"))
    opencode_dir = xdg_data_home / "opencode"
    if not opencode_dir.exists():
        return result

    db_paths = []
    primary_db = opencode_dir / "opencode.db"
    if primary_db.exists():
        db_paths.append(primary_db)

    for db_path in sorted(opencode_dir.glob("opencode-*.db")):
        if db_path not in db_paths:
            db_paths.append(db_path)

    if not db_paths:
        return result

    messages = []
    seen_message_ids = set()

    for db_path in db_paths:
        conn = None
        try:
            conn = sqlite3.connect(str(db_path))
            conn.row_factory = sqlite3.Row
            cursor = conn.cursor()
            cursor.execute(
                """
                SELECT
                    m.id AS message_id,
                    m.time_created AS message_time_created,
                    m.data AS message_data,
                    p.worktree AS project_worktree,
                    s.directory AS session_directory,
                    s.parent_id AS session_parent_id,
                    pt.id AS part_id,
                    pt.time_created AS part_time_created,
                    pt.data AS part_data
                FROM message m
                JOIN session s ON s.id = m.session_id
                JOIN project p ON p.id = s.project_id
                JOIN part pt ON pt.message_id = m.id
                ORDER BY m.time_created ASC, pt.time_created ASC, pt.id ASC
                """
            )

            grouped = {}
            for row in cursor.fetchall():
                message_id = row["message_id"]
                if message_id in seen_message_ids:
                    continue

                if message_id not in grouped:
                    try:
                        message_data = json.loads(row["message_data"])
                    except (TypeError, json.JSONDecodeError):
                        grouped[message_id] = None
                        continue

                    if row["session_parent_id"] is not None:
                        grouped[message_id] = None
                        continue

                    if message_data.get("role") != "user":
                        grouped[message_id] = None
                        continue

                    grouped[message_id] = {
                        "timestamp_ms": row["message_time_created"] or 0,
                        "worktree": row["project_worktree"] or "",
                        "session_directory": row["session_directory"] or "",
                        "texts": [],
                    }

                entry = grouped.get(message_id)
                if entry is None:
                    continue

                try:
                    part_data = json.loads(row["part_data"])
                except (TypeError, json.JSONDecodeError):
                    continue

                if part_data.get("type") != "text":
                    continue
                if part_data.get("synthetic") is True:
                    continue
                if part_data.get("ignored") is True:
                    continue

                text = sanitize_text(str(part_data.get("text", "")).strip())
                if not text:
                    continue
                entry["texts"].append(text)

            for message_id, entry in grouped.items():
                if entry is None:
                    continue

                text = " ".join(entry["texts"]).strip()
                if not text:
                    continue

                timestamp_ms = entry["timestamp_ms"]
                if cutoff_ms and timestamp_ms and timestamp_ms < cutoff_ms:
                    continue

                project_source = entry["worktree"] or entry["session_directory"]
                project_name = Path(project_source).name if project_source else "unknown"

                if project_filter:
                    filter_value = project_filter.lower()
                    haystacks = [project_name.lower()]
                    if entry["worktree"]:
                        haystacks.append(entry["worktree"].lower())
                    if entry["session_directory"]:
                        haystacks.append(entry["session_directory"].lower())
                    if not any(filter_value in item for item in haystacks):
                        continue

                messages.append({
                    "text": text,
                    "timestamp": ts_to_iso(timestamp_ms) if timestamp_ms else "unknown",
                    "timestamp_ms": timestamp_ms,
                    "project": project_source or "unknown",
                })
                seen_message_ids.add(message_id)
        except sqlite3.Error:
            continue
        finally:
            if conn:
                conn.close()

    if messages:
        result["status"] = "検出"
        result["messages"] = messages
        timestamps = [m["timestamp"] for m in messages if m["timestamp"] != "unknown"]
        if timestamps:
            result["period"] = f"{min(timestamps)} 〜 {max(timestamps)}"

    return result


def main():
    parser = argparse.ArgumentParser(description="AI対話履歴を収集・整形して出力する")
    parser.add_argument("--days", type=int, default=7, help="過去N日分に限定（デフォルト: 7日）")
    parser.add_argument("--project", type=str, default=None, help="プロジェクト名でフィルタ（部分一致）")
    args = parser.parse_args()

    # カットオフ算出
    cutoff_ms = None
    if args.days and args.days > 0:
        cutoff_dt = datetime.now(tz=timezone.utc) - timedelta(days=args.days)
        cutoff_ms = int(cutoff_dt.timestamp() * 1000)

    # 各ソースから収集
    sources = [
        collect_claude_code(cutoff_ms, args.project),
        collect_copilot_chat(cutoff_ms, args.project),
        collect_cline(cutoff_ms),
        collect_roo_code(cutoff_ms),
        collect_windsurf(cutoff_ms),
        collect_antigravity(cutoff_ms),
        collect_codex(cutoff_ms, args.project),
        collect_opencode(cutoff_ms, args.project),
    ]

    # 値は、後のメッセージで見つかったものが前のメッセージに出てくることもあるので、先に全部集める
    values = find_secret_values([m["text"] for s in sources for m in s["messages"]])

    # サマリー生成
    total_messages = sum(len(s["messages"]) for s in sources)
    detected = [s["tool"] for s in sources if s["status"] == "検出"]

    output = {
        "summary": {
            "total_messages": total_messages,
            "detected_tools": detected,
            "filter_days": args.days,
            "filter_project": redact(args.project, values) if args.project else None,
            "collected_at": datetime.now(tz=timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
        },
        "sources": sources,
    }

    # シークレット検出
    secret_warnings = []
    for source in sources:
        for msg in source["messages"]:
            redacted, types = redact_with_types(msg["text"], values)
            # パスは "/" を含む秘密が分割されないように、伏せてから末尾の名前にする。
            # ディレクトリ名も、値が途中で切れないように伏せてから切り詰める
            cut = msg.pop("cut", str)
            msg["project"] = cut(Path(redact(msg["project"], values)).name)
            for label in types:
                secret_warnings.append({
                    "tool": source["tool"],
                    "project": msg["project"],
                    "timestamp": msg.get("timestamp", "unknown"),
                    "type": label,
                    "prompt_excerpt": redacted[:80].replace("\n", " "),
                })
            msg["text"] = redacted[:500]
    output["secret_warnings"] = secret_warnings

    # プロジェクト別集計
    project_stats = {}
    for source in sources:
        for msg in source["messages"]:
            proj = msg.get("project", "unknown")
            if proj not in project_stats:
                project_stats[proj] = {"count": 0, "tools": set()}
            project_stats[proj]["count"] += 1
            project_stats[proj]["tools"].add(source["tool"])
    # setはJSON化できないのでlistに変換
    output["project_stats"] = {
        k: {"count": v["count"], "tools": list(v["tools"])}
        for k, v in sorted(project_stats.items(), key=lambda x: -x[1]["count"])
    }

    # mkstemp は本人だけが読める 0600 で作る
    fd, path = tempfile.mkstemp(prefix="prompt-review-", suffix=".json")
    with os.fdopen(fd, "w", encoding="utf-8", errors="replace") as f:
        json.dump(output, f, ensure_ascii=False, indent=2)
    print(path)


if __name__ == "__main__":
    main()
