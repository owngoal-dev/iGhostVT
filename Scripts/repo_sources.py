"""Read repository sources for `check-repo-invariants.py`: comment and string stripping, and cached file views."""

from __future__ import annotations

import os
import plistlib
import re
from pathlib import Path

SKIP_DIRS = {'.git', 'build', '.build', 'DerivedData'}


# ---------------------------------------------------------------------------
# Source stripping & parsing helpers
# ---------------------------------------------------------------------------


def line_of(text: str, offset: int) -> int:
    return text.count('\n', 0, offset) + 1


def _strip_swift_segment(text: str, i: int, n: int, *, blank_strings: bool, stop_on_paren: bool) -> tuple[list[str], int]:
    """Strip Swift comments (and optionally string contents) preserving every newline."""
    out: list[str] = []
    paren_depth = 0
    while i < n:
        ch = text[i]
        if stop_on_paren:
            if ch == '(':
                paren_depth += 1
            elif ch == ')':
                if paren_depth == 0:
                    return out, i
                paren_depth -= 1

        # Line comment: // ...
        if text.startswith('//', i):
            end = text.find('\n', i)
            end = n if end < 0 else end
            out.append(' ' * (end - i))
            i = end
            continue

        # Nested block comment: /* ... */
        if text.startswith('/*', i):
            depth = 1
            out.append('  ')
            i += 2
            while i < n and depth > 0:
                if text.startswith('/*', i):
                    depth += 1
                    out.append('  ')
                    i += 2
                elif text.startswith('*/', i):
                    depth -= 1
                    out.append('  ')
                    i += 2
                else:
                    out.append('\n' if text[i] == '\n' else ' ')
                    i += 1
            continue

        # String literal: optional raw `#` prefix followed by `"""` or `"`.
        hashes = 0
        if ch == '#':
            j = i
            while j < n and text[j] == '#':
                j += 1
            if j < n and text[j] == '"':
                hashes = j - i
            else:
                out.append('#')
                i += 1
                continue

        if ch == '"' or hashes > 0:
            start_quote = i + hashes
            is_multiline = text.startswith('"""', start_quote)
            open_len = hashes + (3 if is_multiline else 1)
            close_delim = ('"""' if is_multiline else '"') + ('#' * hashes)
            escape_prefix = '\\' + ('#' * hashes)

            if blank_strings:
                out.append(' ' * open_len)
            else:
                out.append(text[i : i + open_len])
            i += open_len

            while i < n:
                if text.startswith(close_delim, i):
                    if blank_strings:
                        out.append(' ' * len(close_delim))
                    else:
                        out.append(close_delim)
                    i += len(close_delim)
                    break

                if text.startswith(escape_prefix + '(', i):
                    interp_open = len(escape_prefix) + 1
                    out.append(' ' * interp_open if blank_strings else text[i : i + interp_open])
                    i += interp_open
                    inner, i = _strip_swift_segment(
                        text, i, n, blank_strings=blank_strings, stop_on_paren=True
                    )
                    out.extend(inner)
                    if i < n and text[i] == ')':
                        out.append(' ' if blank_strings else ')')
                        i += 1
                    continue

                if text.startswith(escape_prefix, i):
                    step = len(escape_prefix)
                    if i + step < n:
                        step += 1
                    chunk = text[i : i + step]
                    if blank_strings:
                        out.append(''.join('\n' if c == '\n' else ' ' for c in chunk))
                    else:
                        out.append(chunk)
                    i += step
                    continue

                c = text[i]
                if blank_strings:
                    out.append('\n' if c == '\n' else ' ')
                else:
                    out.append(c)
                i += 1
            continue

        out.append(ch)
        i += 1

    return out, i


def strip_swift(text: str, *, blank_strings: bool) -> str:
    out, _ = _strip_swift_segment(text, 0, len(text), blank_strings=blank_strings, stop_on_paren=False)
    return ''.join(out)


def strip_go(text: str) -> str:
    """Blank Go comments, string literals, and rune literals preserving newlines."""
    out: list[str] = []
    i, n = 0, len(text)
    while i < n:
        if text.startswith('//', i):
            end = text.find('\n', i)
            end = n if end < 0 else end
            out.append(' ' * (end - i))
            i = end
        elif text.startswith('/*', i):
            end = text.find('*/', i + 2)
            end = n if end < 0 else end + 2
            out.append(''.join('\n' if c == '\n' else ' ' for c in text[i:end]))
            i = end
        elif text[i] == '`':
            end = text.find('`', i + 1)
            end = n if end < 0 else end + 1
            out.append(''.join('\n' if c == '\n' else ' ' for c in text[i:end]))
            i = end
        elif text[i] in ('"', "'"):
            quote = text[i]
            out.append(' ')
            i += 1
            while i < n and text[i] != quote:
                if text[i] == '\\' and i + 1 < n:
                    out.append('  ')
                    i += 2
                else:
                    out.append('\n' if text[i] == '\n' else ' ')
                    i += 1
            if i < n:
                out.append(' ')
                i += 1
        else:
            out.append(text[i])
            i += 1
    return ''.join(out)


def strip_hash_comments(text: str) -> str:
    """Remove `#` comments from shell/YAML files (respecting quoted `#`), preserving newlines."""
    lines: list[str] = []
    for line in text.splitlines(keepends=True):
        ending = '\n' if line.endswith('\n') else ''
        body = line[:-1] if ending else line
        in_single = False
        in_double = False
        escaped = False
        cut = len(body)
        for idx, ch in enumerate(body):
            if escaped:
                escaped = False
                continue
            if ch == '\\' and not in_single:
                escaped = True
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                continue
            if ch == '#' and not in_single and not in_double:
                if idx == 0 or body[idx - 1].isspace() or body[idx - 1] in ';|&()':
                    cut = idx
                    break
        lines.append(body[:cut] + ending)
    return ''.join(lines)


def strip_xcconfig_comments(text: str) -> str:
    """Remove `//` comments from xcconfig files while preserving newlines."""
    lines: list[str] = []
    for line in text.splitlines(keepends=True):
        ending = '\n' if line.endswith('\n') else ''
        body = line[:-1] if ending else line
        idx = body.find('//')
        if idx >= 0:
            body = body[:idx]
        lines.append(body + ending)
    return ''.join(lines)


def find_matching_delimiter(text: str, open_index: int, open_ch: str = '{', close_ch: str = '}') -> int | None:
    """Return index just past the matching `close_ch` for `open_ch` at `open_index`."""
    depth = 0
    for i in range(open_index, len(text)):
        if text[i] == open_ch:
            depth += 1
        elif text[i] == close_ch:
            depth -= 1
            if depth == 0:
                return i + 1
    return None


def is_macos_only_condition(cond: str) -> bool:
    """True when a Swift `#if` condition compiles exclusively on macOS."""
    cond = cond.strip()
    if '||' in cond:
        return False
    # Split top-level `&&` terms and require at least one bare positive `os(macOS)`.
    terms = [term.strip() for term in cond.split('&&')]
    for term in terms:
        while term.startswith('(') and term.endswith(')'):
            term = term[1:-1].strip()
        if re.fullmatch(r'os\s*\(\s*macOS\s*\)', term):
            return True
    return False


def blank_inactive(text: str, conditions: dict[str, bool]) -> str:
    """Blank the `#if` branches `conditions` rules out, preserving newlines; a branch that depends on anything else stays."""

    def value(condition: str) -> bool | None:
        terms = []
        for term in condition.split('||'):
            factors = []
            for factor in term.split('&&'):
                name = factor.strip().removeprefix('!').strip()
                holds = conditions.get(name)
                factors.append(None if holds is None else holds != factor.strip().startswith('!'))
            terms.append(False if False in factors else None if None in factors else True)
        return True if True in terms else None if None in terms else False

    out: list[str] = []
    # One (is active, a branch before it was certain) pair per open `#if`.
    stack: list[tuple[bool, bool]] = []
    for line in text.splitlines(keepends=True):
        directive = re.match(r'\s*#(if|elseif|else|endif)\b(.*)', line)
        if not directive:
            out.append(line if all(active for active, _ in stack) else '\n')
            continue
        out.append('\n')
        word, condition = directive.groups()
        if word == 'endif':
            stack.pop()
            continue
        taken = stack.pop()[1] if word != 'if' else False
        holds = True if word == 'else' else value(condition)
        stack.append((holds is not False and not taken, taken or holds is True))
    return ''.join(out)


class RepoCache:
    """Caches file reads and stripped Swift views across checks."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self._raw: dict[Path, str] = {}
        self._swift_no_comments: dict[Path, str] = {}
        self._swift_code: dict[Path, str] = {}
        self._plist: dict[Path, object] = {}
        self._all_swift: list[Path] | None = None

    def rel(self, path: Path) -> str:
        return path.relative_to(self.root).as_posix()

    def raw(self, path: Path) -> str:
        if path not in self._raw:
            self._raw[path] = path.read_text(encoding='utf-8', errors='replace')
        return self._raw[path]

    def swift_no_comments(self, path: Path) -> str:
        if path not in self._swift_no_comments:
            self._swift_no_comments[path] = strip_swift(self.raw(path), blank_strings=False)
        return self._swift_no_comments[path]

    def swift_code(self, path: Path) -> str:
        if path not in self._swift_code:
            self._swift_code[path] = strip_swift(self.raw(path), blank_strings=True)
        return self._swift_code[path]

    def swift_files(self, *rel_targets: str) -> list[Path]:
        found: list[Path] = []
        for target in rel_targets:
            p = self.root / target
            if not p.exists():
                continue
            if p.is_file():
                if p.suffix == '.swift':
                    found.append(p)
            else:
                found.extend(sorted(p.rglob('*.swift')))
        return found

    def all_swift_files(self) -> list[Path]:
        if self._all_swift is None:
            found: list[Path] = []
            for dirpath, dirnames, filenames in os.walk(self.root):
                dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
                for name in sorted(filenames):
                    if name.endswith('.swift'):
                        found.append(Path(dirpath) / name)
            self._all_swift = found
        return self._all_swift

    def load_plist(self, rel_path: str, violations: list[str], rule: str) -> dict | None:
        path = self.root / rel_path
        if not path.is_file():
            violations.append(f'[{rule}] {rel_path}: required plist file is missing')
            return None
        if path not in self._plist:
            try:
                raw_bytes = path.read_bytes()
                try:
                    self._plist[path] = plistlib.loads(raw_bytes)
                except Exception:
                    # Apple's plist parser accepts `--` inside XML comments (e.g. `--options`),
                    # whereas Python's expat rejects it; strip XML comments before retrying.
                    if raw_bytes.startswith(b'bplist'):
                        raise
                    cleaned = re.sub(rb'<!--.*?-->', b'', raw_bytes, flags=re.DOTALL)
                    self._plist[path] = plistlib.loads(cleaned)
            except Exception as error:
                violations.append(f'[{rule}] {rel_path}: failed to parse plist ({error})')
                return None
        data = self._plist[path]
        if not isinstance(data, dict):
            violations.append(f'[{rule}] {rel_path}: top-level plist object must be a dict')
            return None
        return data
