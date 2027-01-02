"""collect.py の出力に、検出した秘密の文字列が残らないことを偽の入力で検査する。"""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/collect.py"


def write_jsonl(path, entries):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(e) + "\n" for e in entries), encoding="utf-8")


def collect(prompts):
    with tempfile.TemporaryDirectory() as home:
        write_jsonl(Path(home) / ".claude/history.jsonl", [
            {"display": text, "timestamp": 1_000 + i, "project": "/work/demo", "sessionId": "h"}
            for i, text in enumerate(prompts)
        ])
        env = {"HOME": home, "TMPDIR": home, "PATH": os.environ["PATH"]}
        run = subprocess.run(
            [sys.executable, str(SCRIPT), "--days", "0"],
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


if __name__ == "__main__":
    unittest.main()
