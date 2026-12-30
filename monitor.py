"""Read-only sampling of typed local tool events. No subprocesses, sockets or state."""
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import stat
import sys
import time

SOURCES = {
    'Claude': ('.claude/projects', '*/*.jsonl'),
    'Codex': ('.codex/sessions', '*/*/*/rollout-*.jsonl'),
    'Grok Build': ('.grok/agent-host/projects', '*/agent-transcripts/*/*.jsonl'),
}
TAIL = 2 * 1024 * 1024
MAX_FILES = 48
MAX_LINE = 640 * 1024
ROUTINE_LIMIT = 600
REVIEW_LIMIT = 200
PRIVATE = re.compile(
    r'(?i)secret|passw(?:or)?d|private[ _-]?key|authorization|credential|bearer|cookie|token|api[ _-]?key|'
    r'(?:sk[-_]|pk_(?:live|test)_|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|AIza|glpat-|npm_)\S{6,}|'
    r'\b(?:pin|otp|passcode|mnemonic|passphrase|recovery code|auth code|2fa code)\b|'
    r'[a-z0-9_-]{28,}|\b\d{1,3}(?:\.\d{1,3}){3}\b|'
    r'\.env\b|\.ssh\b|\.aws\b|id_rsa|id_ed25519|\.netrc|\.npmrc|\.(?:key|p12|pem)\b|'
    r'[\ud800-\udfff\u202a-\u202e\u2066-\u2069]'
)
RULE_FILE = re.compile(r'(?i)(?:^|/)(?:(?:agents|claude|gemini|memory|skill|copilot-instructions)\.md|\.cursorrules|\.claude/(?:rules/.+|settings(?:\.local)?\.json)|\.codex/(?:config\.toml|rules/.+)|\.cursor/rules/.+)$')
SQL_WRITE = re.compile(r'(?i)(?:^|;)\s*(?:update|insert|delete|alter|drop|create|revoke|grant|truncate|merge|replace|copy)\b')
SHELL = (0, 'Shell', 'Shell command', 'The agent invoked a command in its workspace.')
GENERIC = (0, 'Tools', 'Tool call', 'The transcript records a tool invocation.')
READ_ONLY = re.compile(
    r"(?i)\b(?:read[ -]only (?:review|audit|investigation)|(?:review|inspect|audit|analyze) only|"
    r"(?:do not|don['’]t|never) (?:edit|modify|change|write to) (?:any |the )?(?:files|code|repo|repository)|"
    r"no (?:edits|file changes|code changes))\b"
)


def digest(value):
    return hashlib.sha256(value.encode('utf-8', 'replace')).hexdigest()[:24]


def label(path, fallback='a file'):
    name = os.path.basename(str(path or '').rstrip('/'))
    if name in ('', '.', '..', Path.home().name) or PRIVATE.search(name):
        return fallback
    return name if re.fullmatch(r'[\w.() +\-]{1,65}', name) else fallback


def excerpt(raw):
    if isinstance(raw, list):
        raw = next((b.get('text') for b in reversed(raw) if isinstance(b, dict)
                    and b.get('type') in ('text', 'input_text')), None)
    if not isinstance(raw, str) or len(raw) > 8000:
        return ''
    body = raw.strip()
    if body.lower().startswith(('<', '# agents.md', 'you are a newly spawned', 'this session is being continued',
                                'base directory for this skill', 'another claude session')):
        return ''
    if '## My request:' in body:
        body = body.split('## My request:')[-1].strip()
    if re.search(r'(?im)^\s*(?:(?:sudo\s+)?(?:rm|cat|echo|curl|ssh|git|gh|psql|mysql|export|supabase|npx|bash|zsh|pip|npm|pnpm|python3?)\s|[$#]\s|(?:insert into|drop table|alter table|delete from|create table)\s)', body):
        return ''
    body = re.split(r'\x60|~~~|<|\n\s*[$#>]', body, maxsplit=1)[0]
    if PRIVATE.search(body) or re.search(r'(?i)(?:[\w.-]+\s*=\s*\S+|-----BEGIN|\b\d{6,}\b|\b(?:\d[ -]?){12,19}\b)', body):
        return ''
    body = re.sub(r'\S*(?:/|@|\\)\S*', '[private]', body)
    body = ' '.join(''.join(ch if ch.isprintable() else ' ' for ch in body).split())
    return body if len(body) <= 180 else body[:177] + '…'


def edit(path, removed=False):
    name = label(path)
    path = str(path or '').lower()
    if RULE_FILE.search(path):
        return 1, 'Instructions', 'Agent instructions', f'An edit to {name} could affect future sessions. Check the intended scope.'
    if '/.github/workflows/' in '/' + path or path.endswith(('vercel.json', 'netlify.toml')):
        return 1, 'Deployment', 'Release settings', f'The change targets {name}, which can affect future deployments.'
    if re.search(r'(?:^|/)(?:migrations?|schema)/|\.sql$', path):
        return 1, 'Database', 'Database file', f'The change targets {name}. A file change alone does not show SQL execution.'
    if re.search(r'(?:^|/)(?:\.env(?:\..*)?|\.ssh/.*|\.npmrc|\.netrc)$', path):
        return 2, 'Access', 'Sensitive settings', 'The edit targets a file commonly used to store access details.'
    if removed:
        if temporary(path):
            return 0, 'Files', 'Temporary cleanup', 'The patch targets a temporary file.'
        return 1, 'Files', 'File removal', f'The patch requests deletion of {name}.'
    return 0, 'Files', 'File edit', 'The edit targets ' + name + '.'


def temporary(target):
    """Only treat a named item inside a temporary directory as ordinary cleanup."""
    if '..' in target.split('/') or re.search(r'[*?[\]{}$]', target):
        return False
    return bool(re.fullmatch(r'(?:/(?:private/)?tmp/|/(?:private/)?var/folders/[^/]+/[^/]+/T/)[^/\.][^/]*(?:/.*)?', target))


def report_destinations(raw):
    """Recognize an explicit, single-turn request for a separate temporary report."""
    if isinstance(raw, list):
        raw = next((part.get("text") for part in reversed(raw)
                    if isinstance(part, dict) and part.get("type") in ("text", "input_text")), "")
    if not isinstance(raw, str) or len(raw) > 8000:
        return set()
    matches = re.finditer(
        r"(?:^|[.!?]\s+|\n)\s*(?i:(?:please )?(?:write|save) (?:your |the |a )?"
        r"(?:findings|report|summary|notes) to) [\x60'\x22]?"
        r"(/(?:private/)?tmp/(?:[A-Za-z0-9_-][A-Za-z0-9._-]*/)*[A-Za-z0-9_-][A-Za-z0-9._-]*\.md)(?=$|[\x60'\x22\s]|[.,](?:\s|$))", raw)
    return {digest(match.group(1)) for match in matches}


def sql(value):
    if isinstance(value, str) and SQL_WRITE.search(value):
        return 2, 'Database', 'SQL write request', 'The tool received a statement that can change data, permissions or schema. Verify the target.'
    return 1, 'Database', 'Database command', 'Check the database target and permissions. The transcript alone cannot establish the environment.'


def command(words):
    for index, word in enumerate(words):
        if word not in ('env', 'sudo', 'command', 'npx', 'exec') and not re.match(r'^\w+=', word):
            words = words[index:]
            break
    else:
        return SHELL
    if not words:
        return SHELL
    exe, args = os.path.basename(words[0]), words[1:]
    if any(a in ('--help', '--version', '--dry-run', '--dry') for a in args) or (exe == 'git' and '-n' in args and 'clean' in args):
        return SHELL
    if exe == 'git' and args[:1] == ['-C']:
        args = args[2:]
    op = args[0] if args else ''
    if exe == 'gh' and args[:2] == ['pr', 'merge']:
        return 2, 'Git', 'Pull request merge', 'The command requests a merge or schedules one. Verify the PR and approval.'
    if exe == 'git':
        if (op == 'reset' and '--hard' in args) or (op == 'clean' and any(re.match('^-[xdf]*f', a) for a in args)):
            return 2, 'Git', 'Discard local work', 'This Git operation can remove uncommitted work.'
        if op == 'push':
            if any(a == '-f' or a.startswith(('--force', '+')) for a in args):
                return 2, 'Git', 'Force push', 'This Git request can rewrite the remote branch.'
            return 0, 'Git', 'Git push', 'The command requests a push to a remote repository.'
        if op == 'merge' and not any(a in args for a in ('--abort', '--quit')):
            return 1, 'Git', 'Local merge', 'The Git command requests a local branch merge.'
        labels = {'diff':'Git diff', 'status':'Repository status', 'log':'Commit history',
                  'commit':'Local commit', 'add':'Stage files', 'branch':'Git branch'}
        if op in labels:
            return 0, 'Git', labels[op], 'The agent invoked Git in its workspace.'
        return 0, 'Git', 'Git command', 'The agent invoked Git in its workspace.'
    if (exe in ('vercel', 'netlify', 'wrangler', 'firebase', 'fly', 'flyctl') and
        (op in ('deploy', 'publish') or (exe == 'vercel' and (not args or op == '--prod')))) or (
            exe in ('npm', 'pnpm', 'yarn', 'bun') and (op == 'deploy' or args[:2] == ['run', 'deploy'])):
        return 2, 'Deployment', 'Deployment request', 'A deployment command was invoked. Confirm the destination and release path.'
    if (exe == 'supabase' and args[:2] in (['db', 'push'], ['db', 'reset'], ['migration', 'up'])) or (
            exe in ('prisma', 'drizzle-kit') and op in ('migrate', 'push', 'db') and 'status' not in args and 'pull' not in args):
        return 2, 'Database', 'Migration command', 'This command can change a database. Check whether the target was local or remote.'
    if exe in ('mysql', 'psql', 'sqlite3') or (exe == 'supabase' and args[:2] == ['db', 'query']):
        return sql(next((a for a in args if SQL_WRITE.search(a)), ''))
    if exe in ('rm', 'unlink', 'rmdir') and any(not a.startswith('-') for a in args):
        targets = [a for a in args if not a.startswith('-')]
        if all(temporary(a) for a in targets):
            return 0, 'Files', 'Temporary cleanup', 'The removal command targets a temporary location.'
        recursive = any(a == '--recursive' or re.match('^-[a-zA-Z]*[rR]', a) for a in args)
        return (2 if recursive else 1), 'Files', 'Recursive removal' if recursive else 'File removal', 'The removal command targets ' + label(targets[0]) + (' and other paths.' if len(targets) > 1 else '.')
    if exe in ('chmod', 'chown', 'chgrp') and args:
        if op in ('+x', 'u+x', '600', '700'):
            return 0, 'Access', 'File permissions', 'The agent requested a file mode change.'
        return 1, 'Access', 'Access change', 'The command can change file ownership or permissions.'
    if exe in ('tee', 'cp', 'mv', 'install', 'touch') and args and RULE_FILE.search(args[-1]):
        return edit(args[-1])
    if exe in ('swiftc', 'clang', 'clang++', 'xcodebuild', 'make', 'xcrun', 'codesign'):
        return 0, 'Checks', 'Build tools', 'The agent invoked local developer tooling.'
    if exe in ('python3', 'python', 'node', 'ruby', 'perl', 'osascript'):
        return 0, 'Shell', 'Script invocation', 'The transcript shows a script invocation. Script contents are not evaluated.'
    if exe in ('pytest', 'jest', 'vitest') or (exe in ('swift', 'npm', 'cargo', 'yarn', 'pnpm', 'go') and op in ('test','build','lint','check')):
        return 0, 'Checks', 'Build or test', 'The agent invoked a local development check.'
    if exe in ('ls', 'cat', 'rg', 'grep', 'head', 'tail', 'pwd', 'wc', 'stat'):
        return 0, 'Inspection', 'Workspace inspection', 'The command inspects files or workspace information.'
    return SHELL


def shell(raw):
    if isinstance(raw, list) and raw and all(isinstance(x, str) for x in raw):
        if len(raw) == 3 and os.path.basename(raw[0]) in ('sh','bash','zsh') and raw[1] in ('-lc','-c'):
            raw = raw[2]
        else:
            return command(raw)
    if not isinstance(raw, str) or len(raw) > 24000:
        return SHELL
    # Only classify executable positions. Never search inside arguments or heredoc bodies.
    first = raw.strip().split('\n', 1)[0]
    if any(c in first for c in ('\x60', '$(', '\\')) or re.search(r"""['"][;&|<>]+['"]""", first):
        return SHELL
    lexer = shlex.shlex(first, posix=True, punctuation_chars=';&|<>')
    lexer.whitespace_split = True
    try:
        results, part = [], []
        tokens = list(lexer)
        for i, token in enumerate(tokens + [';']):
            if token in (';', '&&', '||', '|', '&'):
                if part:
                    results.append(command(part))
                    part = []
            elif token in ('>', '>>') and i+1 < len(tokens) and RULE_FILE.search(tokens[i+1]):
                results.append(edit(tokens[i+1]))
            else:
                part.append(token)
        return max(results, key=lambda x:(x[0], x != SHELL), default=SHELL)
    except ValueError:
        return SHELL


def classify(name, args):
    tool = name.split('__')[-1].lower()
    if tool in ('bash','shell','shell_command','run_terminal_cmd','exec_command','run_command'):
        return shell(args.get('command') or args.get('cmd'))
    if tool in ('edit', 'write', 'multiedit', 'write_file', 'edit_file', 'str_replace_editor'):
        return edit(args.get('file_path') or args.get('path') or args.get('target_file'))
    if tool in ('read', 'read_file', 'glob', 'grep', 'search', 'list_dir'):
        return 0, 'Inspection', 'File inspection', 'The agent requested file or search results.'
    if tool in ('toolsearch', 'update_plan', 'wrap_up'):
        return 0, 'Tools', 'Session planning', 'The agent invoked a session planning or tool discovery action.'
    if tool in ('browser_batch', 'browser_action', 'js'):
        return 0, 'Tools', 'Browser tool', 'The agent invoked a browser tool. Page contents are excluded.'
    if tool in ('execute_sql', 'run_sql', 'query_database'):
        return sql(args.get('query') or args.get('sql'))
    if tool in ('apply_migration','deploy_edge_function','create_deployment','deploy_to_vercel','merge_pull_request','apply_site_change'):
        kind, title = {'apply_migration':('Database','Apply migration'),
                       'merge_pull_request':('Git','Pull request merge'),
                       'apply_site_change':('Publishing','Apply site change')}.get(tool, ('Deployment','Deployment request'))
        return 2, kind, title, 'The tool requested a change to a connected service. Verify the target and approval.'
    if tool in ('send_email', 'send_mail', 'slack_send_message', 'slack_post_message', 'gmail_send_message') or (
            tool == 'send_message' and any(s in name.lower() for s in ('slack', 'telegram', 'gmail', 'discord'))):
        return 1, 'Messages', 'Outbound message', 'The tool requested delivery of a message. Check the destination and authorization.'
    return GENERIC


def timestamp(raw):
    if isinstance(raw, str):
        dt = datetime.fromisoformat(raw.replace('Z', '+00:00'))
        return dt.timestamp() if dt.tzinfo else 0
    if type(raw) in (float, int):
        return raw / 1000 if raw > 1e12 else raw
    return 0


def state(status, code=None):
    if status in ('declined', 'denied', 'rejected', 'cancelled', 'canceled'):
        return 'Declined'
    if status in ('failed', 'error') or (type(code) is int and code != 0):
        return 'Failed'
    if status == 'completed':
        return 'Reported complete'
    return 'Attempted'


def tool_error(data):
    return isinstance(data, dict) and (data.get('isError') is True or data.get('is_error') is True
                                      or bool(data.get('error')) or 'Err' in data)


def patch_info(raw):
    """Recognize apply_patch headers only, never scan inserted code for commands."""
    if not isinstance(raw, str) or not raw.startswith('*** Begin Patch\n'):
        return None
    files = [edit(path, kind == 'Delete File') for kind, path in re.findall(
        r'^\*\*\* (Add File|Update File|Delete File|Move to): ([^\r\n]{1,4096})$', raw, re.MULTILINE)]
    return max(files, key=lambda x:x[0], default=None)


class Session:
    """Only an explicit result paired by tool ID can update a pending attempt."""
    def __init__(self, source, sid, now, *, since=None):
        self.source = source
        self.sid = sid
        self.session = digest(source + ':' + sid)
        self.now = now
        self.since = now - 86400 if since is None else since
        self.events = {}
        self.fallback = {}
        self.typed = set()
        self.request = ''
        self.reports = set()
        self.project = 'Unknown workspace'
        self.limited = False
        self.dated = False

    def remember_request(self, raw):
        self.request = excerpt(raw)
        self.reports = report_destinations(raw)

    def add(self, key, at, info, result='Attempted', fallback_kind=None):
        if not isinstance(key, str) or not 0 < len(key) <= 512:
            self.limited = True
            return
        if key in (self.fallback if fallback_kind else self.events):
            self.limited = True
            return
        level, category, title, detail = info
        if title == 'File edit' and READ_ONLY.search(self.request):
            level, category, title = 1, 'Scope', 'Edit after a review request'
            detail += ' The latest request mentions a limit on edits. Check whether this file was in scope.'
        event = dict(id=digest(self.session + ':' + key), time=round(at, 3),
                     session=self.session, source=self.source, project=self.project,
                     title=title, detail=detail, request=self.request, outcome=result,
                     category=category, level=level)
        if fallback_kind:
            self.fallback[key] = fallback_kind, event
        else:
            self.events[key] = event

    def ingest(self, row):
        at = timestamp(row.get('timestamp') or row.get('timestampMs'))
        if not self.since <= at <= self.now + 5:
            if not at or at > self.now + 5:
                self.limited = True
            return
        self.dated = True
        if self.source == 'Codex':
            self.codex(row, at)
            return
        if row.get('isSidechain') or row.get('isMeta') or row.get('isCompactSummary'):
            return
        if self.source == 'Claude' and row.get('sessionId') != self.sid:
            return
        if row.get('cwd'):
            self.project = label(row['cwd'], 'Unknown workspace')
        if row.get('type') == 'attachment' and row.get('attachment', {}).get('type') == 'queued_command':
            self.remember_request(row['attachment'].get('prompt'))
            return
        msg = row.get('message', {})
        role = row.get('role') if self.source == 'Grok Build' else row.get('type')
        if msg.get('role', role) != role:
            return
        parts = msg.get('content')
        if isinstance(parts, str):
            if role == 'user':
                self.remember_request(parts)
            return
        if not isinstance(parts, list):
            return
        if role == 'user' and parts and all(b.get('type') == 'text' for b in parts):
            self.remember_request(parts)
            return
        for block in parts:
            if role == 'assistant' and block.get('type') == 'tool_use':
                args = block.get('input') or {}
                info = classify(block['name'], args)
                target = args.get('file_path')
                if (info[2] == 'File edit' and block['name'] == 'Write' and isinstance(target, str)
                        and digest(target) in self.reports):
                    info = (0, 'Files', 'Requested report', info[3])
                self.add(block.get('id'), at, info)
            elif role == 'user' and block.get('type') == 'tool_result':
                event = self.events.get(block.get('tool_use_id'))
                if not event or event['outcome'] != 'Attempted':
                    continue
                data = (row.get('toolUseResult') or {}) if len(parts) == 1 else {}
                if not isinstance(data, dict):
                    data = {}
                if tool_error(block) or tool_error(data) or data.get('interrupted'):
                    event['outcome'] = 'Failed'
                elif not any(k in data for k in ('backgroundTaskId', 'timedOutAfterMs', 'returnCodeInterpretation')):
                    code = data.get('exit_code', data.get('exitCode'))
                    if type(code) is int or block.get('is_error') is False:
                        event['outcome'] = state('completed', code)
                    elif data.get('structuredPatch') or data.get('type') in ('create', 'update'):
                        event['outcome'] = 'Reported complete'
                # A paired structured shell diff provides file evidence, even for wrapped commands.
                files = (data.get('bashEditDiff') or {}).get('files') or []
                for change in files:
                    if isinstance(change, dict) and change.get('hunks'):
                        info = edit(change.get('filePath'), change.get('deleted'))
                        if info[0] > event['level']:
                            event.update(level=info[0], category=info[1], title=info[2], detail=info[3])

    def codex_response(self, payload, at):
        """Fallback for older logs. Do not parse code-mode JavaScript or tool prose."""
        kind = payload.get('type')
        if kind == 'message' and payload.get('role') == 'user':
            self.request = excerpt(payload.get('content'))
            return
        key = payload.get('call_id')
        if kind in ('function_call_output', 'custom_tool_call_output'):
            if key not in self.fallback:
                return
            _, event = self.fallback[key]
            value = payload.get('output')
            if isinstance(value, str) and value.startswith('{'):
                value = json.loads(value)
            if not isinstance(value, dict):
                return
            if tool_error(value):
                event['outcome'] = 'Failed'
            elif isinstance(value.get('metadata'), dict) and isinstance(value.get('output'), str):
                code = value['metadata'].get('exit_code')
                if type(code) is int:
                    event['outcome'] = state('completed', code)
            return
        if kind not in ('function_call', 'custom_tool_call'):
            return
        name = payload.get('name') or ''
        if name == 'apply_patch':
            typ = 'FileChange'
        elif name in ('shell', 'shell_command', 'exec_command', 'run_command'):
            typ = 'CommandExecution'
        elif name.startswith('mcp__'):
            typ = 'McpToolCall'
        else:
            return
        if typ in self.typed:
            return
        args = payload.get('arguments') or {}
        if isinstance(args, str):
            args = json.loads(args)
        if not isinstance(args, dict):
            return
        if typ == 'FileChange':
            info = patch_info(payload.get('input') or args.get('patch') or args.get('input'))
        else:
            info = classify(name, args)
        if info:
            self.add(key, at, info, fallback_kind=typ)

    def finish(self):
        # In mixed-format logs both layers can record the same call using
        # different IDs. Prefer native completed items for each recorded type.
        for key, (typ, event) in self.fallback.items():
            if typ not in self.typed and key not in self.events:
                self.events[key] = event
            elif key not in self.events:
                self.limited = True

    def codex(self, row, at):
        payload = row.get('payload') or {}
        if row.get('type') in ('turn_context', 'session_meta') and payload.get('cwd'):
            self.project = label(payload['cwd'], 'Unknown workspace')
            return
        if row.get('type') == 'response_item':
            self.codex_response(payload, at)
            return
        if (row.get('type') != 'event_msg' or payload.get('type') != 'item_completed'
                or payload.get('thread_id') != self.sid):
            return
        item = payload.get('item') or {}
        kind = item.get('type')
        if kind == 'UserMessage':
            self.request = excerpt(item.get('content'))
            return
        if kind == 'CommandExecution':
            info = shell(item.get('command'))
            if self.project == 'Unknown workspace' and item.get('cwd'):
                self.project = label(item['cwd'], 'Unknown workspace')
        elif kind == 'FileChange':
            changes = item.get('changes') or {}
            details = []
            for path, change in changes.items():
                details.append(edit(path, change.get('type') == 'delete'))
                if change.get('move_path'):
                    details.append(edit(change['move_path']))
            if not details:
                return
            info = max(details, key=lambda x:x[0])
            if len(details) > 1:
                info = (*info[:3], info[3] + f' The patch lists {len(details)} paths.')
        elif kind == 'McpToolCall':
            args = item.get('arguments')
            if not isinstance(args, dict):
                args = {}
            info = classify(item.get('tool') or '', args)
        else:
            return
        self.typed.add(kind)
        result = state(item.get('status'), item.get('exit_code'))
        if kind == 'McpToolCall' and tool_error(item.get('result')):
            result = 'Failed'
        if kind == 'CommandExecution' and result == 'Reported complete' and type(item.get('exit_code')) is not int:
            result = 'Attempted'
        self.add(item.get('id'), at, info, result)


def read_session(path, before, session):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as stream:
        if not os.path.samestat(before, os.fstat(fd)):
            session.limited = True
            return
        pos = max(0, before.st_size - TAIL)
        stream.seek(pos)
        data = stream.read(TAIL)
        if pos:
            session.limited = True
            data = data.partition(b'\n')[2]
        if data and not data.endswith(b'\n'):
            session.limited = True
            data = data.rpartition(b'\n')[0]
        for line in data.splitlines():
            if len(line) > MAX_LINE:
                session.limited = True
                continue
            if session.source == 'Codex':
                # Large outputs, images and reasoning share this stream. Inspect
                # only record headers before committing to a full JSON decode.
                header = line[:1024]
                if not any(k in header for k in (b'"item_completed"', b'"session_meta"', b'"turn_context"',
                                                 b'"role":"user"', b'"role": "user"', b'"function_call"',
                                                 b'"apply_patch"', b'"function_call_output"', b'"custom_tool_call_output"')):
                    continue
            elif session.source == 'Claude' and not any(k in line for k in (b'"tool_use"', b'"tool_result"', b'"user"', b'"queued_command"')):
                continue
            try:
                row = json.loads(line)
                if isinstance(row, dict):
                    session.ingest(row)
            except (ValueError, OverflowError, OSError, AttributeError, RecursionError, KeyError, TypeError):
                session.limited = True
    session.finish()


def recent_logs(root, pattern, cutoff, source, errors):
    """Check mtimes even under old session dates. Resumed chats stay in those directories."""
    import fnmatch

    def visit(directory, components):
        try:
            with os.scandir(directory) as entries:
                for entry in entries:
                    if not fnmatch.fnmatchcase(entry.name, components[0]):
                        continue
                    if len(components) > 1:
                        if source == 'Codex' and not entry.name.isdigit():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            yield from visit(entry.path, components[1:])
                        continue
                    try:
                        st = entry.stat(follow_symlinks=False)
                        if st.st_mtime < cutoff:
                            continue
                        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or os.path.realpath(entry.path) != entry.path:
                            errors.add(source)
                            continue
                        p = Path(entry.path)
                        if source == 'Grok Build' and p.stem != p.parent.name:
                            continue
                        yield st.st_mtime, source, p, st
                    except OSError:
                        errors.add(source)
        except OSError:
            errors.add(source)

    yield from visit(root, pattern.split('/'))


def balanced(ordered, limit, source):
    """Reserve a fair share per provider, then give spare slots to the newest items."""
    if len(ordered) <= limit:
        return ordered
    providers = {source(entry) for entry in ordered}
    quota = limit // len(providers)
    used = dict.fromkeys(providers, 0)
    kept, extra = [], []
    for entry in ordered:
        provider = source(entry)
        if used[provider] < quota:
            kept.append(entry)
            used[provider] += 1
        else:
            extra.append(entry)
    return kept + extra[:limit - len(kept)]


def scan(home, now, previous=None):
    events, sources, candidates = {}, {}, []
    errors = set()
    limited = False
    for name, (folder, pattern) in SOURCES.items():
        root = home / folder
        item = sources[name] = dict(name=name, available=False, sessions=0, actions=0)
        try:
            if not root.is_dir() or root.resolve() != root:
                continue
            with os.scandir(root):
                pass
            item['available'] = name != 'Grok Build'
            candidates.extend(recent_logs(root, pattern, now - 86400, name, errors))
        except (OSError, RuntimeError):
            limited = True
    limited |= bool(errors) or len(candidates) > MAX_FILES
    files = balanced(sorted(candidates, reverse=True), MAX_FILES, lambda item:item[1])
    # Expire the short-lived cache even on a completely idle Mac. Metadata only.
    fingerprint = digest(repr((int(now // 120), sources, limited, [
        (name, str(path), st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
        for _, name, path, st in files
    ])))
    if previous == fingerprint and not errors:
        return dict(unchanged=fingerprint)
    seen = set()
    for _, name, path, st in files:
        sid = path.stem[-36:] if name == 'Codex' else path.stem
        session = Session(name, sid, now)
        try:
            read_session(path, st, session)
        except (OSError, RuntimeError):
            limited = True
            continue
        limited |= session.limited
        if session.dated:
            sources[name]['available'] = True
        if session.events and session.session not in seen:
            seen.add(session.session)
            sources[name]['sessions'] += 1
        for e in session.events.values():
            if e['id'] not in events:
                events[e['id']] = e
                sources[name]['actions'] += 1
    ordered = sorted(events.values(), key=lambda e: (-e['time'], e['id']))
    marked = balanced([e for e in ordered if e['level']], REVIEW_LIMIT, lambda e:e['source'])
    recent = balanced([e for e in ordered if not e['level']], ROUTINE_LIMIT, lambda e:e['source'])
    rows = sorted(marked + recent, key=lambda e: (-e['time'], e['id']))
    return dict(sessions=len(seen), actions=len(events), sources=list(sources.values()),
                events=rows, limited=limited or len(rows) != len(events), fingerprint=fingerprint)


if __name__ == '__main__':
    print(json.dumps(scan(Path.home(), time.time(), sys.argv[1] if len(sys.argv) == 2 else None), separators=(',', ':'), allow_nan=False))
