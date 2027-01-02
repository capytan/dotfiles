import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = os.environ.get('COLLECT_SH') or str(Path(__file__).resolve().parent.parent / 'scripts' / 'collect.sh')
BASH = os.environ.get('COLLECT_BASH', 'bash')


class CollectTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.home = self.base / 'home'
        self.project = self.base / 'work' / 'proj'
        self.home.mkdir()
        self.project.mkdir(parents=True)
        (self.base / 'tmp').mkdir()
        self.env = {'PATH': os.environ['PATH'], 'HOME': str(self.home), 'TMPDIR': str(self.base / 'tmp'),
                    'GIT_CONFIG_NOSYSTEM': '1'}

    def write(self, path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content.encode() if isinstance(content, str) else json.dumps(content).encode())

    def git(self, cwd, *args):
        subprocess.run(['git', '-C', str(cwd), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', *args],
                       env=self.env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def collect(self, cwd=None):
        run = subprocess.run([BASH, SCRIPT], cwd=str(cwd or self.project), env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, check=True)
        path = re.search(r'^output: (.*)$', run.stdout, re.M).group(1)
        return Path(path).read_text(encoding='utf-8', errors='replace')

    def section(self, out, name):
        return re.search(rf'^=== {re.escape(name)} ===\n(.*?)(?=^=== |\Z)', out, re.M | re.S).group(1)

    def test_secrets_in_settings_do_not_reach_the_output(self):
        server = {'type': 'http', 'url': 'https://DUMMYURL.example.invalid/?k=DUMMYQUERY',
                  'headers': {'X-Custom': 'DUMMYHEADER'}, 'env': {'A': 'DUMMYMCPENV'}, 'args': ['DUMMYARG']}
        self.write(self.project / '.mcp.json', {'mcpServers': {'a': server}})
        self.write(self.home / '.claude.json', {
            'mcpServers': {'b': server, 'filesystem': {'command': 'x', 'args': ['/srv/DUMMYARGDIR']}},
            'projects': {str(self.project): {'mcpServers': {'c': server}}}})
        self.write(self.project / '.claude' / 'settings.local.json', {
            'env': {'A': 'DUMMYENV'},
            'hooks': {'Stop': [{'hooks': [
                {'type': 'command', 'command': 'deploy --password=DUMMYHOOKPASSWORD'},
                {'type': 'http', 'url': 'https://DUMMYHOOKURL.invalid', 'headers': {'A': 'DUMMYHOOKHEADER'}}]}]},
            'permissions': {'allow': ['Bash(deploy --password=DUMMYALLOWPASSWORD *)',
                                      'WebFetch(domain:DUMMYDOMAIN)']}})
        out = self.collect()
        self.assertEqual(re.findall(r'DUMMY\w*', out), [])
        self.assertIn('Bash(deploy …*) [possible-secret] x1', out)
        self.assertIn('"possible-secret"', self.section(out, 'hooks'))
        for value in ({'x': 'DUMMYDICT'}, ['/srv/DUMMYLIST', {'y': 'DUMMYNESTED'}], 'DUMMYSTRING'):
            self.write(self.home / '.claude.json', {'mcpServers': {'filesystem': {'command': 'x', 'allowedDirectories': value}}})
            self.assertEqual(re.findall(r'DUMMY\w*', self.collect()), [])

    def test_missing_empty_and_broken_files_are_told_apart(self):
        for content, expected in ((None, '(no file)'), ('', '(empty file)'), ('{broken', '(cannot load:')):
            if content is not None:
                for path in (self.project / '.mcp.json', self.home / '.claude.json'):
                    self.write(path, content)
            out = self.collect()
            mcp = self.section(out, 'MCP')
            self.assertEqual(mcp.count(expected), 3, mcp)
            self.assertEqual('incomplete' in mcp, content is not None)
            self.assertIn('=== SKILL FULL CONTENT', out)
        self.assertIn('filesystem_present: unknown', out)

    def test_mcp_servers_come_from_the_files_claude_code_reads(self):
        self.git(self.project, 'init', '-q')
        self.git(self.project, 'commit', '-q', '--allow-empty', '-m', 'i')
        worktree = self.base / 'work' / 'wt'
        self.git(self.project, 'worktree', 'add', '-q', str(worktree), '-b', 'wt')
        self.write(self.home / '.claude.json', {
            'mcpServers': {name: {'command': 'x'} for name in ('user-only', 'dup', 'dup-no', 'dup-wait')},
            'projects': {str(self.project): {'mcpServers': {'dup': {'type': 'sse', 'url': 'u'}}}}})
        self.write(self.base / 'work' / '.mcp.json', {'mcpServers': {'parent': {'type': 'streamable-http', 'url': 'u'}}})
        self.write(worktree / '.mcp.json', {'mcpServers': {
            'no': {'command': 'x'}, 'dup-no': {'command': 'x'}, 'dup-wait': {'command': 'x'}, 'yes': {'command': 'x'},
            'off': {'command': 'x'}, 'url-only': {'url': 'u'}, 'empty': {}}})
        self.write(worktree / '.claude' / 'settings.json',
                   {'disabledMcpjsonServers': ['no', 'dup-no'], 'enabledMcpjsonServers': ['yes'],
                    'disabledMcpServers': ['off'], 'mcpServers': {'ignored': {}}})
        self.write(worktree / '.claude' / 'settings.local.json', '{broken')
        mcp = self.section(self.collect(worktree), 'MCP')
        self.assertIn('servers(6): dup, dup-wait, yes, parent, user-only, dup-no\n', mcp)
        for row in ('server=dup scope=local type=sse status=enabled',
                    'server=dup scope=user type=stdio status=shadowed',
                    'server=parent scope=project type=http status=pending-approval',
                    'server=no scope=project type=stdio status=rejected',
                    'server=dup-no scope=user type=stdio status=enabled',
                    'server=dup-wait scope=user type=stdio status=enabled',
                    'server=yes scope=project type=stdio status=approved',
                    'server=off scope=project type=stdio status=disabled',
                    'server=url-only scope=project type=(invalid: url without type) status=skipped',
                    'server=empty scope=project type=(invalid: no command) status=skipped',
                    'approval settings not read: --- local:',
                    'ignored (Claude Code does not read mcpServers from settings)'):
            self.assertIn(row, mcp)

    def test_allowed_directories_are_printed_as_kinds(self):
        paths = [str(self.base), 'a\0b', '/a\0b', str(self.home)]
        self.write(self.home / '.claude.json', {
            'mcpServers': {'filesystem': {'command': 'x', 'args': paths}}, 'projects': {'/a\0b': {}}})
        out = self.collect()
        self.assertIn('allowedDirectories: 2 (contains-home, home)\n', out)
        self.assertIn('=== allowedTools count ===\n--- user:', out)

    def test_allow_rule_flags(self):
        expected = {
            'Bash(rm *)': 'recursive-delete, any-target',
            'Bash(rm -f *)': 'recursive-delete, any-target',
            'Bash(rm:*)': 'recursive-delete, any-target',
            'Bash(rm file*)': 'any-target',
            'Bash(rm -rf /*)': 'recursive-delete, any-target, targets-root-or-home',
            'Bash(rm -rf "$HOME")': 'recursive-delete, targets-root-or-home',
            'Bash(rm -rf ./dist/*)': 'recursive-delete, any-target',
            'Bash(find . -exec rm -r {} +)': 'recursive-delete',
            'Bash(echo a#b && rm -rf /)': 'recursive-delete, targets-root-or-home',
            'Bash(eval "rm -rf /")': 'recursive-delete, targets-root-or-home',
            'Bash(if x; then sudo reboot; fi)': 'sudo',
            'Bash(git rm -r *)': '',
            'Bash(docker run --rm *)': '',
            'Bash(make 2>&1 *)': '',
            'Bash(make >/dev/null *)': '',
            'Bash(command -v *)': '',
            'Bash(grep "a>b" *)': 'unchecked',
            'Bash(cd x && make *)': 'unchecked',
            'Bash(make > out.log *)': 'redirect',
            'Bash(git push *)': 'force-push, any-ref',
            'Bash(git *)': 'force-push, any-ref',
            'Bash(git push origin feature/*)': 'force-push, any-ref',
            'Bash(git push origin +main)': 'force-push, names-main',
            'Bash(git --git-dir x push --force origin main)': 'force-push, names-main',
            'Bash(git push --force)': 'force-push, any-ref',
            'Bash(git push --mirror origin)': 'force-push, any-ref',
            'Bash(git push origin topic)': '',
            'Bash(sudo *)': 'any-command, sudo',
            'Bash(bash -c *)': 'any-command',
            'Bash(bash*)': 'any-command',
            'Bash(*)': 'any-command',
        }
        # One rule per settings file, so three rules share a run
        files = (self.home / '.claude' / 'settings.json', self.project / '.claude' / 'settings.json',
                 self.project / '.claude' / 'settings.local.json')
        rules = list(expected)
        for start in range(0, len(rules), len(files)):
            batch = rules[start:start + len(files)]
            for path, rule in zip(files, batch + [None] * 2):
                self.write(path, {'permissions': {'allow': [rule] if rule else []}})
            lines = re.findall(r'^count: 1\n(.*)$', self.section(self.collect(), 'allowedTools count'), re.M)
            self.assertEqual(len(lines), len(batch))
            for rule, line in zip(batch, lines):
                with self.subTest(rule=rule):
                    found = re.search(r'\[(.*)\] x1$', line)
                    self.assertEqual(found.group(1) if found else '', expected[rule], line)

    def test_skill_descriptions_and_symlink_provenance(self):
        dots = self.base / 'dots'
        self.write(dots / 'skills' / 'linked' / 'SKILL.md', '---\r\nname: linked\r\ndescription: crlf desc\r\n---\r\n')
        self.git(dots, 'init', '-q')
        self.git(dots, 'commit', '-q', '--allow-empty', '-m', 'i')
        self.git(dots, 'remote', 'add', 'origin', 'https://u:DUMMYREMOTE@example.invalid/dots.git?t=DUMMYQUERY')
        self.write(self.project / '.claude' / 'skills' / 'multi' / 'SKILL.md',
                   '---\nname: multi\ndescription: |\n  first line\n  second line\n---\n')
        (self.home / '.claude').mkdir()
        (self.home / '.claude' / 'skills').symlink_to(dots / 'skills')
        out = self.collect()
        self.assertIn('crlf desc', self.section(out, 'skill descriptions'))
        self.assertIn('description: crlf desc\n', self.section(out, 'SKILL FRONTMATTER'))
        inventory = self.section(out, 'SKILL INVENTORY')
        self.assertRegex(inventory, r'multi/SKILL.md .*desc_chars=24 symlink=no')
        self.assertRegex(inventory, r'linked/SKILL.md .*desc_chars=10 symlink=yes')
        provenance = self.section(out, 'SKILL SYMLINK PROVENANCE')
        self.assertIn('git_remote=https://example.invalid/dots.git ', provenance)
        self.assertIn('repo_path=skills/linked/', provenance)
        self.assertNotIn('DUMMY', out)
        (self.home / '.claude' / 'skills').unlink()
        (self.home / '.claude' / 'skills' / 'file-link').mkdir(parents=True)
        (self.home / '.claude' / 'skills' / 'file-link' / 'SKILL.md').symlink_to(dots / 'skills' / 'linked' / 'SKILL.md')
        (self.home / '.claude' / 'skills' / 'gone').symlink_to(self.base / 'nowhere')
        provenance = self.section(self.collect(), 'SKILL SYMLINK PROVENANCE')
        self.assertIn('link=file-link ', provenance)
        self.assertIn('repo_path=skills/linked/', provenance)
        self.assertIn('link=gone target=(broken link)', provenance)
        (self.home / '.claude' / 'skills' / 'group').symlink_to(dots / 'skills')
        out = self.collect()
        self.assertIn(f'link=linked target={dots}/skills/linked\n', self.section(out, 'SKILL SYMLINK PROVENANCE'))
        self.assertRegex(self.section(out, 'SKILL INVENTORY'), rf'file-link/SKILL.md .*target={dots}/skills/linked\n')

    def test_a_newline_in_a_file_name_counts_once(self):
        self.write(self.project / 'a\nb', '')
        self.assertIn('project_files: 1\n', re.sub(r'project_files: +', 'project_files: ', self.collect()))


if __name__ == '__main__':
    unittest.main()
