"""collect.py の出力に、検出した秘密の文字列が残らないことを偽の入力で検査する。"""

import contextlib
import importlib.util
import json
import os
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/collect.py"


def write_jsonl(path, entries):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(e) + "\n" for e in entries), encoding="utf-8")


def collect(prompts, project="/work/demo", args=()):
    with tempfile.TemporaryDirectory() as home:
        write_jsonl(Path(home) / ".claude/history.jsonl", [
            {"display": text, "timestamp": 1_000 + i, "project": project, "sessionId": "h"}
            for i, text in enumerate(prompts)
        ])
        env = {"HOME": home, "TMPDIR": home, "PATH": os.environ["PATH"]}
        run = subprocess.run(
            [sys.executable, str(SCRIPT), "--days", "0", *args],
            env=env, capture_output=True, text=True, check=True,
        )
        return Path(run.stdout.strip()).read_text(encoding="utf-8")


class RedactionTests(unittest.TestCase):
    def test_no_secret_remains_in_output(self):
        # push protection と gitleaks に止められないように、偽のキーは実行時に組み立てる
        body = "Ab1" * 14
        anthropic = "sk-" + "ant-" + "api03-" + body[:10] + "_" + body
        github = "gh" + "p_" + body
        slack = "xox" + "b-" + body
        pem_body = "MIIE" + body
        pem = "-----BEGIN OPENSSH " + "PRIVATE KEY-----\n" + pem_body + "\n-----END OPENSSH " + "PRIVATE KEY-----"
        password = "pass" + "word=" + body
        # 2 つのパターンが重なる
        overlap = "to" + "ken=" + "Bear" + "er " + body
        secrets = [anthropic, github, slack, pem_body, body]

        with tempfile.TemporaryDirectory() as home:
            project = "/work/" + github
            prompts = [
                "key " + anthropic,
                "x" * 490 + " " + github,
                "y" * 70 + " " + slack,
                pem,
                password,
                overlap,
            ]
            write_jsonl(Path(home) / ".claude/history.jsonl", [
                {"display": text, "timestamp": 1_000 + i, "project": project, "sessionId": "h"}
                for i, text in enumerate(prompts)
            ])
            write_jsonl(Path(home) / ".claude/projects" / ("-work-" + github) / "s.jsonl", [
                {"type": "user", "cwd": project, "message": {"content": "session " + anthropic}},
            ])

            env = {"HOME": home, "TMPDIR": home, "PATH": os.environ["PATH"]}
            run = subprocess.run(
                [sys.executable, str(SCRIPT), "--days", "0", "--project", github],
                env=env, capture_output=True, text=True, check=True,
            )
            path = Path(run.stdout.strip())
            self.assertEqual(path.parent, Path(home))
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            output = path.read_text(encoding="utf-8")

        data = json.loads(output)
        self.assertEqual(data["summary"]["total_messages"], 7)
        self.assertEqual(len([w for w in data["secret_warnings"] if w["type"] == "Private Key"]), 1)
        for secret in secrets:
            # 切り詰めや部分一致で残る断片も検出するために、両端で比べる
            self.assertNotIn(secret[:8], output)
            self.assertNotIn(secret[-8:], output)

    def test_value_after_an_overlapping_match_is_redacted(self):
        # 値が空の行の次に、別のキーと値が続くと、同じパターンの一致が重なる
        output = collect([
            "to" + "ken:\npass" + "word: FAKE-first-value",
            "sec" + "ret:\n  pass" + "word: FAKE-second-value",
        ])
        self.assertNotIn("FAKE-", output)

    def test_one_warning_per_message_and_type(self):
        output = collect(["to" + "ken=FAKE\n" + "to" + "ken=FAKE"])
        self.assertEqual(len(json.loads(output)["secret_warnings"]), 1)

    def assert_redacted(self, cases):
        """cases は {名前: (入力, 残ってはいけない値)}"""
        output = collect([text for text, _ in cases.values()])
        for name, (_, value) in cases.items():
            with self.subTest(name):
                self.assertNotIn(value, output)

    def test_key_formats(self):
        # push protection と gitleaks に止められないように、偽のキーは実行時に組み立てる
        body = "Fake0" * 8
        pgp = "-----BEGIN PGP " + "PRIVATE KEY BLOCK-----\n\nlQFake0pgpbody\n-----END PGP " + "PRIVATE KEY BLOCK-----"
        self.assert_redacted({
            "sk-proj": ("s" + "k-proj-" + "a_b-" + body, body),
            "sk-svcacct": ("s" + "k-svcacct-" + "c_d-" + body, body),
            "github_pat": ("github" + "_pat_" + "11FAKE_" + body, body),
            "ghs": ("gh" + "s_" + body, body),
            "ghs with JWT": ("gh" + "s_1_" + body + ".eyFake." + "sig0" * 5, "sig0" * 5),
            "AKIA": ("id AK" + "IA" + "FAKE0KEY" * 2 + " です", "FAKE0KEY"),
            "ASIA": ("AS" + "IA" + "FAKE1KEY" * 2, "FAKE1KEY"),
            "PGP": (pgp, "lQFake0pgpbody"),
            "redis": ("redis" + "://user:FAKE-redis-a@localhost:6379/0", "FAKE-redis-a"),
            "rediss without user": ("rediss" + "://:FAKE-redis-b@localhost", "FAKE-redis-b"),
        })

    def test_assignment_syntaxes(self):
        key = "pass" + "word"
        self.assert_redacted({
            "JSON": ('{"' + key + '": "FAKE-json"}', "FAKE-json"),
            "JSON with space": ('{"client_sec' + 'ret": "head FAKE-tail"}', "FAKE-tail"),
            "escaped JSON": ('{\\"' + key + '\\": \\"FAKE-escaped\\"}', "FAKE-escaped"),
            "quoted with space": (key + "='head FAKE-quoted'", "FAKE-quoted"),
            ":=": (key + " := FAKE-walrus", "FAKE-walrus"),
            "==": (key + " == FAKE-equal", "FAKE-equal"),
            "===": (key + " === FAKE-strict", "FAKE-strict"),
            "!=": (key + " != FAKE-unequal", "FAKE-unequal"),
            "=>": ('"' + key + '" => "FAKE-rocket"', "FAKE-rocket"),
            "YAML block": (key + ": |\n  FAKE-block-1\n\n  FAKE-block-2\nnext: visible", "FAKE-block"),
            "Basic": ("to" + "ken: Basic FAKE-basic", "FAKE-basic"),
        })

    def test_detected_value_is_redacted_where_it_reappears(self):
        key = "pass" + "word"
        value = "Fake-Zz91-value"
        symbol = "Fake!only!symbols"
        output = collect([
            "まず " + value + " を試した",
            key + ": " + value,
            '{"' + key + '":"' + symbol + '","a":1}',
            "postgres" + "://app:Fake9dbvalue@db/x と to" + "ken=Fake7query&user=bob",
            symbol + " Fake9dbvalue Fake7query",
        ])
        for secret in (value, symbol, "Fake9dbvalue", "Fake7query"):
            self.assertNotIn(secret, output)

    def test_ordinary_words_are_not_redacted_elsewhere(self):
        key = "pass" + "word"
        words = ["string", "abc123", "process.env.DB_PASS", "correct-horse", "20270102"]
        output = collect([key + ": " + w for w in words] + ["残る語 " + " ".join(words)])
        self.assertIn("残る語 " + " ".join(words), output)

    def test_reappearance_when_text_follows_the_value(self):
        key = "pass" + "word"
        tails = ["を使う", "`", "」", "。", "|x", "#x", ")", ",b=1"]
        values = [f"Fake9tail{i}" for i in range(len(tails))]
        output = collect(
            [f"{key}={value}{tail}" for value, tail in zip(values, tails)]
            + ["Authorization: " + "Bear" + "er Fake9bearer", " / ".join(values) + " / Fake9bearer"]
        )
        for value in [*values, "Fake9bearer"]:
            self.assertNotIn(value, output)

    def test_review_syntaxes(self):
        key = "pass" + "word"
        q, qq = '\\"', '\\\\\\"'
        self.assert_redacted({
            "escaped JSON with space": ("{" + q + key + q + ": " + q + "head FAKE-esc" + q + "}", "FAKE-esc"),
            "double escaped JSON": ("{" + qq + key + qq + ": " + qq + "head FAKE-dbl" + qq + "}", "FAKE-dbl"),
            "Authorization Basic": ("Authorization: " + "Bas" + "ic FAKEbasicvalue", "FAKEbasicvalue"),
            "YAML block with comment": (key + ": | # note\n  FAKE-commented", "FAKE-commented"),
            "Python annotation": (key + ': str = "FAKE-py"', "FAKE-py"),
            "TS annotation": (key + ": string = 'FAKE-ts'", "FAKE-ts"),
            "AWS suffix": ("AWS_SECRET_ACCESS_" + "KEY_PROD=FAKE-aws", "FAKE-aws"),
            "AWS suffix quoted": ("aws_secret_" + 'key_x = "head FAKE-lazy"', "FAKE-lazy"),
            "ghu": ("gh" + "u_" + "Fake1" * 8, "Fake1Fake1"),
            "ghr": ("gh" + "r_" + "Fake2" * 8, "Fake2Fake2"),
            "xapp": ("xa" + "pp-1-FAKE-" + "Fake3" * 4, "Fake3Fake3"),
            "sk-admin": ("s" + "k-admin-" + "Fake4" * 8, "Fake4Fake4"),
        })

    def test_paths_urls_and_later_query_parameters_are_not_redacted_elsewhere(self):
        words = ["/work/app2", "~/work/app3", "https://example.com/v2", "version=20270102"]
        output = collect([
            "PWD=/work/app2", "PWD=~/work/app3", "to" + "ken: https://example.com/v2",
            "to" + "ken=Fake9query&version=20270102", "残る語 " + " ".join(words),
        ], project="/work/app2")
        self.assertIn("残る語 " + " ".join(words), output)
        self.assertEqual(list(json.loads(output)["project_stats"]), ["app2"])

    def test_detected_value_is_redacted_in_project_names(self):
        value = "Fake9-project-value"
        output = collect(["pass" + "word: " + value], project="/work/" + value, args=["--project", value])
        self.assertNotIn(value, output)

    def test_detected_value_is_redacted_before_project_name_is_cut(self):
        value = "Fake9-directory-value"
        with tempfile.TemporaryDirectory() as home:
            write_jsonl(Path(home) / ".claude/projects" / ("-work-" + value) / "s.jsonl", [
                {"type": "user", "message": {"content": "pass" + "word: " + value}},
            ])
            # AppData の場所は OS で違うので両方に置く
            for appdata in ("Library/Application Support", ".config"):
                user = Path(home) / appdata / "Code/User"
                history = user / "globalStorage/saoudrizwan.claude-dev/tasks" / value / "api_conversation_history.json"
                history.parent.mkdir(parents=True)
                history.write_text('[{"role": "user", "content": "x"}]', encoding="utf-8")
                db = user / "workspaceStorage" / value / "state.vscdb"
                db.parent.mkdir(parents=True)
                with contextlib.closing(sqlite3.connect(db)) as conn, conn:
                    conn.execute("CREATE TABLE ItemTable (key TEXT, value TEXT)")
                    conn.execute("INSERT INTO ItemTable VALUES (?, ?)", (
                        "memento/interactive-session", '{"history": {"ask": [{"text": "x"}]}}'))
            log = Path(home) / ".gemini/antigravity/brain" / value / ".system_generated/logs/a.txt"
            log.parent.mkdir(parents=True)
            log.write_text("x", encoding="utf-8")
            env = {"HOME": home, "TMPDIR": home, "PATH": os.environ["PATH"]}
            run = subprocess.run(
                [sys.executable, str(SCRIPT), "--days", "0"],
                env=env, capture_output=True, text=True, check=True,
            )
            output = Path(run.stdout.strip()).read_text(encoding="utf-8")
        projects = [m["project"] for source in json.loads(output)["sources"] for m in source["messages"]]
        self.assertEqual(len(projects), 4)
        for project in projects:
            self.assertTrue(project.startswith("[REDACTED"), project)
        for fragment in ("Fake9", "directory", "-value"):
            self.assertNotIn(fragment, output)

    def test_reappearance_of_a_later_word_or_a_prefix(self):
        key = "pass" + "word"
        scheme = "Bas" + "ic "
        cases = {
            "2nd word in quotes": (key + ': "user Fake9second"', "Fake9second"),
            "2nd word in block": (key + ": |\n  user Fake9block2", "Fake9block2"),
            "key: value in block": ("sec" + "ret: |\n  db: Fake9nested", "Fake9nested"),
            "Basic in quotes": ('"to' + 'ken": "' + scheme + 'Fake9quoted"', "Fake9quoted"),
            "colon": (key + "=Fake9colon:x", "Fake9colon"),
            "bold": ("**" + key + ": Fake9bold**", "Fake9bold"),
            "br": (key + ": Fake9break<br>", "Fake9break"),
            "close tag": (key + ": Fake9ptag</p>", "Fake9ptag"),
            "literal newline": (key + "=Fake9literal\\nnext", "Fake9literal"),
            "call": (key + "=Fake9call).run()", "Fake9call"),
            "after comma": (key + "=a,Fake9comma", "Fake9comma"),
            "after semicolon": (key + "=a;Fake9semi", "Fake9semi"),
            "leading bracket": (key + "=<Fake9bracket>", "Fake9bracket"),
            "@ later in URL": ("postgres" + "://app:Fake9conn@h/x?mail=a@b.c", "Fake9conn"),
        }
        output = collect(
            [text for text, _ in cases.values()]
            + [" / ".join(value for _, value in cases.values())]
        )
        for name, (_, value) in cases.items():
            with self.subTest(name):
                self.assertNotIn(value, output)

    def test_authorization_and_annotation_syntaxes(self):
        auth, basic, q = "Author" + "ization", "Bas" + "ic ", '\\"'
        key = "pass" + "word"
        self.assert_redacted({
            "escaped JSON": ("{" + q + auth + q + ": " + q + basic + "FAKEauthesc" + q + "}", "FAKEauthesc"),
            "subscript": ('headers["' + auth + '"] = "' + basic + 'FAKEauthsub"', "FAKEauthsub"),
            "rocket": ('"' + auth + '" => "' + basic + 'FAKEauthrocket"', "FAKEauthrocket"),
            "f-string": (auth + ': f"' + basic + '{FAKEauthfstr}"', "FAKEauthfstr"),
            "pair": ('Set("' + auth + '", "' + basic + 'FAKEauthpair")', "FAKEauthpair"),
            "token scheme": (auth + ": to" + "ken FAKEauthtoken", "FAKEauthtoken"),
            "optional field": (key + "?: string = 'FAKE-optional'", "FAKE-optional"),
            "definite field": (key + "!: string = 'FAKE-definite'", "FAKE-definite"),
            "xoxe": ("xo" + "xe-1-" + "Fake6" * 4, "Fake6Fake6"),
            "sk after literal newline": ("\\ns" + "k-proj-" + "Fake7" * 8, "Fake7Fake7"),
            "sk after URL encoding": ("q%3Ds" + "k-proj-" + "Fake8" * 8, "Fake8Fake8"),
        })

    def test_sk_dash_inside_a_word_is_not_a_key(self):
        words = "task-admin-dashboard-refactoring-notes risk-proj-migration-plan-for-2027"
        self.assertIn(words, collect([words]))

    def test_long_value_is_redacted_where_it_reappears(self):
        value = "Fake9" + "a" * 507
        self.assertNotIn("a" * 20, collect(["pass" + "word: " + value, value]))

    def test_keys_after_escapes_and_colors(self):
        body = "Fake7" * 8
        sk = "s" + "k-proj-" + body
        akia = "AK" + "IA" + "FAKE0KEY" * 2
        prefixes = ["q%3d", "\x1b[32m", "\x1b[38;5;208m", "\\u003d", "\\x3d"]
        self.assert_redacted({
            **{f"sk after {p!r}": (p + sk, body) for p in prefixes},
            **{f"AKIA after {p}": (p + akia, "FAKE0KEY") for p in ["Credential%3D", "a%2F", "\\u003D"]},
        })

    def test_github_app_tokens_after_letters(self):
        mixed, lower = "Fake8" * 8, "fake8" * 8
        ghs = "gh" + "s_"
        cases = {f"after {p!r}": (p + ghs + mixed, mixed) for p in ["\x1b[K", "\x1b[0;1m", "\x1b[m"]}
        # 大文字の無い本体は、語の途中の例外だけで検出する
        for i, p in enumerate(["\\n", "\\x3d", "\\u003d", "%3d"]):
            cases[f"lower after {p!r}"] = (p + ghs + lower + str(i), lower + str(i))
        cases["sk with capitals"] = ("x" + "s" + "k-proj-" + "Fake6" * 8, "Fake6Fake6")
        for name, case in cases.items():
            with self.subTest(name):
                self.assertNotIn(case[1], collect([case[0]]))

    def test_ordinary_text_is_not_redacted(self):
        author = "author" + "ization"
        texts = {
            "comma": f"Fix {author}, token validation and retries",
            "comma basic": f"{author}, basic authentication",
            "colon": f"{author}: to" + "ken validation",
            "gh inside a word": "highs_and_lows_per_region_by_month_2027_summary",
        }
        output = collect(list(texts.values()))
        for name, text in texts.items():
            with self.subTest(name):
                self.assertIn(text, output)

    def test_words_around_a_value_are_not_redacted_elsewhere(self):
        words = ("issue-2027 sha256sum claude-opus-5 Python3.12 feature/v2-login Qwen2.5-Coder Node20 "
                 "src/components/Button2.tsx C:\\dev\\App2 oauth2Client.getToken()")
        key = "to" + "ken"
        output = collect([
            f"{key}: 'see {words} in section'",
            '{"' + key + '":null,"models":["a","claude-opus-5","Abc9defgh"]}',
            f"残る語 {words} Abc9defgh",
        ])
        texts = [m["text"] for m in json.loads(output)["sources"][0]["messages"]]
        self.assertIn(f"残る語 {words} Abc9defgh", texts)

    def test_reappearing_candidates(self):
        spec = importlib.util.spec_from_file_location("collect", SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        def candidates(line, label="Secret", seen=None):
            return module.reappearing_candidates(line, label, set() if seen is None else seen)

        self.assertIn("Fake9 の 値", candidates("Fake9 の 値"))
        self.assertIn("Fake9word", candidates("Fake9wordを"))
        self.assertIn("Fake9head", candidates("Fake9head&b=1"))
        self.assertNotIn("Ab9second", candidates("x&y,Ab9second"))
        self.assertNotIn("v=Ab9second", candidates("x,v=Ab9second"))
        self.assertNotIn("Fake9name", candidates("Fake9name@host99"))
        self.assertIn("Fake9name", candidates("Fake9name@host99", "X Connection String"))
        self.assertEqual([], candidates("http://host9/x"))
        self.assertIn("Fake9a:b", candidates("Fake9a:b&c=1"))
        self.assertIn("Fake9&pw#x", candidates("Fake9&pw#x の"))
        seen = set()
        candidates("Fake9twice", seen=seen)
        self.assertEqual([], candidates("Fake9twice", seen=seen))
        self.assertEqual([], candidates("a" * 3000 + " Ab9beyond"))

    def test_optional_types_and_nested_escapes(self):
        key = "pass" + "word"
        q, deep = '\\"', '\\\\\\"'
        self.assert_redacted({
            "Optional": (key + ': Optional[str] = "FAKE-opt"', "FAKE-opt"),
            "or None": (key + ': str | None = "FAKE-none"', "FAKE-none"),
            "nested quote": ("{" + q + key + q + ": " + q + "a " + deep + "b" + deep + " FAKE-inner" + q + "}", "FAKE-inner"),
        })

    def test_access_key_id_needs_boundaries(self):
        key_id = "AK" + "IA" + "FAKE0KEY" * 2
        for word in ("X" + key_id, key_id + "Z"):
            with self.subTest(word[:1]):
                self.assertIn(word, collect([word]))


if __name__ == "__main__":
    unittest.main()
