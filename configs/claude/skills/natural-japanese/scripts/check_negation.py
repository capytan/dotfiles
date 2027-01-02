#!/usr/bin/env python3
"""否定対比の候補を一覧にする。

使い方: command python3 -I check_negation.py <file>   （引数なしなら標準入力）
指摘は候補であり、残すかどうかは references/negation.md の「残してよい条件」で判断する。
"""
import os
import re
import sys

# -I では script のディレクトリが sys.path に入らないので、隣の check_touten を明示して読む
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_touten import sentences, strip_markup  # noqa: E402

NEGATION = re.compile(
    r"ではな|じゃな|ではありません|でもありません|でもない|というより|よりむしろ"
    r"|単なる|ただの|だけでなく|のみならず|わけでは|は不要|要らない"
)
# 「迷わない。」のような動詞の短い否定は語で拾えないので、短い否定の文を候補にする
SHORT_NEGATIVE = re.compile(r"^.{1,10}(ない|ません|不要)[。！]?$")


def check(text):
    findings = []
    for lineno, s, quoted in sentences(strip_markup(text)):
        if quoted:
            continue
        hits = sorted(set(NEGATION.findall(s)))
        if SHORT_NEGATIVE.match(s):
            hits.append("短い否定の文")
        if hits:
            findings.append((lineno, s, hits))
    return findings


def main():
    text = open(sys.argv[1], encoding="utf-8").read() if len(sys.argv) > 1 else sys.stdin.read()
    findings = check(text)
    for lineno, s, hits in findings:
        print(f"L{lineno}: {' / '.join(hits)}\n    {s}")
    print(f"\n候補 {len(findings)} 件")


if __name__ == "__main__":
    main()
