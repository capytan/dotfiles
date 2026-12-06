# Refreshing the References

Run only when the user asks to update the criteria. A review never triggers it. Refresh every `references/*.md` together; a partial refresh leaves the pools inconsistent.

## 1. Official documentation

1. context7 MCP: `resolve-library-id` for "claude code", then `query-docs` for CLAUDE.md, skills, and agents. Skip if context7 is unavailable
2. `WebSearch` for current guidance on `code.claude.com` and `docs.anthropic.com`
3. `WebFetch` https://code.claude.com/docs/en/skills, https://code.claude.com/docs/en/sub-agents, https://code.claude.com/docs/en/memory, https://code.claude.com/docs/en/best-practices

## 2. Community insights

Sources: GitHub (starred repos, issues), tech blogs, Zenn, Qiita, dev.to, Reddit. Judge by stars, likes, citations. Tag each finding with the credibility tier defined in each reference file's header (`[official]`, `[semi-official]`, `[community:high]`, `[community:mid]`, `[community:low]`). Only `[community:mid]` and above may change the criteria.

## 3. Diff and update

Compare findings against:

| Pool | Official | Community |
|------|----------|-----------|
| CLAUDE.md | `claude-md-official-best-practices.md` | `claude-md-community-practices.md` |
| SKILL.md | `skill-official-best-practices.md` | `skill-community-practices.md` |
| Agent | `agent-official-best-practices.md` | `agent-community-practices.md` |

- Official wins on conflict; note the conflict
- Propagate anything that changes a finding into the matching `*-quality-criteria.md` and `*-anti-patterns.md`, and into `cross-artifact-checks.md` when a cross-artifact check is affected
- Keep `[custom]` criteria that official docs don't cover. Confirm with the user before removing one
- Record what changed in the matching `## <file>.md` section of `changelog.md` (create the section in alphabetical order if missing), never in the reference file itself: assessors read the criteria and anti-patterns files in full on every review
- Set `last_updated` to today on every `references/*.md` file, including unchanged ones and `changelog.md`

## Recording rules

- Quote the source text directly; don't summarize
- Record the source URL and retrieval date for every item
- Tag every item with its credibility tier
