#!/usr/bin/env python3
"""Enforce architectural, platform, packaging, and workflow invariants mechanically.

Pure Python 3 standard library only (including `plistlib` and `json`) with zero
macOS-only tools so the same script gates local macOS builds (`make check`,
`make mac-zip-check`) and Linux CI (`ubuntu-latest`) identically.

Usage: check-repo-invariants.py [repo-root]

Exit 0 when all checks pass, 65 on any invariant violation, 66 on bad usage.
"""

from __future__ import annotations

import json
import os
import plistlib
import re
import sys
import time
from pathlib import Path

SKIP_DIRS = {'.git', 'build', '.build', 'DerivedData'}

PRODUCTION_SWIFT_ROOTS = (
    'iGhostVT',
    'iGhostVTWidgets',
    'GhostRemote',
    'iGhostVTCLI',
    'iGhostVTDaemon',
    'iGhostVTDaemonShared',
    'iGhostVTIO',
    'iGhostVTMCP',
    'iGhostVTRemote',
    'Shared',
)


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


# ---------------------------------------------------------------------------
# Invariant checks (1..13)
# ---------------------------------------------------------------------------


def check_01_no_project_generators(repo: RepoCache, violations: list[str]) -> None:
    """1. Reject XcodeGen/Tuist/root Package.swift project generators."""
    rule = 'no-project-generators'
    root_package = repo.root / 'Package.swift'
    if root_package.exists():
        violations.append(f'[{rule}] Package.swift: root Package.swift is forbidden (project.pbxproj is hand-written)')

    forbidden_names = {'project.yml', 'Project.swift', 'Tuist', 'Tuist.swift'}
    for dirpath, dirnames, filenames in os.walk(repo.root):
        for name in list(dirnames):
            if name in SKIP_DIRS:
                dirnames.remove(name)
                continue
            if name in forbidden_names:
                rel = repo.rel(Path(dirpath) / name)
                violations.append(f'[{rule}] {rel}: project generator directory is forbidden')
                dirnames.remove(name)
        for name in filenames:
            if name in forbidden_names:
                rel = repo.rel(Path(dirpath) / name)
                violations.append(f'[{rule}] {rel}: project generator file is forbidden')


def check_02_remote_spm_and_build_settings(repo: RepoCache, violations: list[str]) -> None:
    """2. Remote SPM only, no bridging header, no libroothide/libroot linker flags."""
    rule = 'spm-and-build-settings'
    pbx_path = repo.root / 'iGhostVT.xcodeproj/project.pbxproj'
    if not pbx_path.is_file():
        violations.append(f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: missing project file')
        return
    pbx = repo.raw(pbx_path)

    for match in re.finditer(r'\bXCLocalSwiftPackageReference\b', pbx):
        line = line_of(pbx, match.start())
        violations.append(
            f'[{rule}] iGhostVT.xcodeproj/project.pbxproj:{line}: local Swift package reference is forbidden'
        )

    remote_section = re.search(
        r'/\* Begin XCRemoteSwiftPackageReference section \*/(.*?)/\* End XCRemoteSwiftPackageReference section \*/',
        pbx,
        re.DOTALL,
    )
    if not remote_section or 'libghostty-spm' not in remote_section.group(1):
        violations.append(
            f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: must declare an XCRemoteSwiftPackageReference for libghostty-spm'
        )

    forbidden_pbx = [
        (re.compile(r'\bSWIFT_OBJC_BRIDGING_HEADER\b'), 'SWIFT_OBJC_BRIDGING_HEADER is forbidden'),
        (re.compile(r'(?i)(?:libroot(?:hide)?|-lroot(?:hide)?)\b'), 'libroothide/libroot linker flag is forbidden'),
    ]
    for pattern, reason in forbidden_pbx:
        for match in pattern.finditer(pbx):
            line = line_of(pbx, match.start())
            violations.append(f'[{rule}] iGhostVT.xcodeproj/project.pbxproj:{line}: {reason}')

    config_dir = repo.root / 'Configuration'
    if config_dir.is_dir():
        for xcconfig in sorted(config_dir.glob('*.xcconfig')):
            stripped = strip_xcconfig_comments(repo.raw(xcconfig))
            for pattern, reason in forbidden_pbx:
                for match in pattern.finditer(stripped):
                    line = line_of(stripped, match.start())
                    violations.append(f'[{rule}] {repo.rel(xcconfig)}:{line}: {reason}')


def check_03_process_spawning_boundary(repo: RepoCache, violations: list[str]) -> None:
    """3. Enforce process-spawning boundary across app/widgets/CLI and daemon proxy."""
    rule = 'process-spawn-boundary'
    no_spawn_pattern = re.compile(
        r'\bProcess\s*\('
        r'|\bNSTask\b'
        r'|\bposix_spawn\w*'
        r'|\bforkpty\b'
        r'|\bpopen\b'
        r'|(?<!\.)\bsystem\s*\('
        r'|\bDarwin\.system\s*\('
        r'|\b(?:execve|execvp|execl|execlp|execle|execv)\b'
    )
    for path in repo.swift_files('iGhostVT', 'iGhostVTWidgets', 'GhostRemote', 'iGhostVTCLI'):
        code = repo.swift_code(path)
        for match in no_spawn_pattern.finditer(code):
            line = line_of(code, match.start())
            token = match.group(0).strip()
            violations.append(f'[{rule}] {repo.rel(path)}:{line}: process-spawning API `{token}` is forbidden here')

    daemon_allowed_posix_spawn = {
        'IOSupervisor.swift',
        'RemoteSupervisor.swift',
        'MCPSupervisor.swift',
        'SupervisorSupport.swift',
        'ProcessImage.swift',
    }
    daemon_always_forbidden = re.compile(
        r'\bforkpty\b'
        r'|(?<!\.)\bfork\s*\('
        r'|\bDarwin\.fork\s*\('
        r'|\bexecve\b'
        r'|\bNSTask\b'
        r'|\bProcess\s*\('
    )
    daemon_posix_spawn = re.compile(r'\bposix_spawn\w*')

    for path in repo.swift_files('iGhostVTDaemon', 'iGhostVTDaemonShared'):
        code = repo.swift_code(path)
        for match in daemon_always_forbidden.finditer(code):
            line = line_of(code, match.start())
            token = match.group(0).strip()
            violations.append(f'[{rule}] {repo.rel(path)}:{line}: `{token}` is forbidden in ighostvtd')
        if path.name not in daemon_allowed_posix_spawn:
            for match in daemon_posix_spawn.finditer(code):
                line = line_of(code, match.start())
                token = match.group(0).strip()
                violations.append(
                    f'[{rule}] {repo.rel(path)}:{line}: `{token}` is only allowed in supervisor launchers'
                )


def check_04_daemon_jetsam_and_no_foundation(repo: RepoCache, violations: list[str]) -> None:
    """4. Keep ighostvtd free of Foundation (on iOS), DateFormatter, and buffered IO types."""
    rule = 'daemon-jetsam-guard'
    foundation_targets = (
        'iGhostVTDaemon',
        'iGhostVTDaemonShared',
        'Shared/Wire',
        'Shared/Protocol/iGhostVTProtocol.swift',
        'Shared/Protocol/iGhostVTXPC.swift',
    )
    import_foundation = re.compile(r'\bimport\s+(?:@\w+\s+)?Foundation\b')
    directive_if = re.compile(r'^\s*#if\b(.*)$')
    directive_elseif = re.compile(r'^\s*#elseif\b(.*)$')
    directive_else = re.compile(r'^\s*#else\b')
    directive_endif = re.compile(r'^\s*#endif\b')

    for path in repo.swift_files(*foundation_targets):
        code = repo.swift_code(path)
        macos_stack: list[bool] = []
        for lineno, line in enumerate(code.splitlines(), start=1):
            if m := directive_if.match(line):
                macos_stack.append(is_macos_only_condition(m.group(1)))
            elif m := directive_elseif.match(line):
                if macos_stack:
                    macos_stack[-1] = is_macos_only_condition(m.group(1))
            elif directive_else.match(line):
                if macos_stack:
                    macos_stack[-1] = False
            elif directive_endif.match(line):
                if macos_stack:
                    macos_stack.pop()
            elif import_foundation.search(line) and not any(macos_stack):
                violations.append(
                    f'[{rule}] {repo.rel(path)}:{lineno}: `import Foundation` outside `#if os(macOS)` '
                    'breaks ighostvtd 6 MB jetsam budget'
                )

    daemon_forbidden = re.compile(
        r'\b(?:DateFormatter|SessionOutputLog|PTYSession|posix_spawnattr_setjetsam\w*)\b'
    )
    for path in repo.swift_files('iGhostVTDaemon', 'iGhostVTDaemonShared'):
        code = repo.swift_code(path)
        for match in daemon_forbidden.finditer(code):
            line = line_of(code, match.start())
            violations.append(f'[{rule}] {repo.rel(path)}:{line}: `{match.group(0)}` is forbidden in ighostvtd')

    date_formatter = re.compile(r'\bDateFormatter\b')
    for path in repo.swift_files(
        'iGhostVTDaemonShared',
        'Shared/Wire',
        'Shared/Protocol/iGhostVTProtocol.swift',
        'Shared/Protocol/iGhostVTXPC.swift',
    ):
        code = repo.swift_code(path)
        for match in date_formatter.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: `DateFormatter` is forbidden in daemon-linked code'
            )


def check_05_no_super_presses_in_swiftui_views(repo: RepoCache, violations: list[str]) -> None:
    """5. Forbid super.presses* outside TerminalWindow and LockableTerminalView."""
    rule = 'no-super-presses'
    allowed = {
        'iGhostVT/Application/TerminalWindow.swift',
        'iGhostVT/Backend/Session/LockableTerminalView.swift',
    }
    pattern = re.compile(r'\bsuper\s*\.\s*presses(?:Began|Changed|Ended|Cancelled)\b')
    for path in repo.swift_files('iGhostVT'):
        rel = repo.rel(path)
        if rel in allowed:
            continue
        code = repo.swift_code(path)
        for match in pattern.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {rel}:{line}: `{match.group(0)}` inside SwiftUI-hosted UIView causes responder recursion'
            )


def check_06_touch_menu_localization(repo: RepoCache, violations: list[str]) -> None:
    """6. Mixed localizations enabled in Info.plist; touch menu matches by identifier, not title."""
    rule = 'touch-menu-localization'
    for plist_rel in ('iGhostVT/Resources/Info.plist', 'GhostRemote/Info.plist'):
        plist = repo.load_plist(plist_rel, violations, rule)
        if plist is not None and plist.get('CFBundleAllowMixedLocalizations') is not True:
            violations.append(
                f'[{rule}] {plist_rel}: CFBundleAllowMixedLocalizations must be true'
            )

    rel = 'iGhostVT/Backend/Session/LockableTerminalView.swift'
    path = repo.root / rel
    if not path.is_file():
        violations.append(f'[{rule}] {rel}: file is missing')
        return
    code = repo.swift_code(path)
    title_cmp = re.compile(r'\.title\s*[!=]=|[!=]=\s*[\w.]+\.title\b')
    for match in title_cmp.finditer(code):
        line = line_of(code, match.start())
        violations.append(
            f'[{rule}] {rel}:{line}: match touch menu items by identifier, never by `.title`'
        )


def check_07_ghostty_config_invariants(repo: RepoCache, violations: list[str]) -> None:
    """7. GhosttyAppConfiguration must not set font-thicken and must set alpha-blending=native when translucent."""
    rule = 'ghostty-config'
    rel = 'iGhostVT/Backend/Theme/GhosttyAppConfiguration.swift'
    path = repo.root / rel
    if not path.is_file():
        violations.append(f'[{rule}] {rel}: file is missing')
        return
    text = repo.swift_no_comments(path)
    code = repo.swift_code(path)

    for match in re.finditer(r'"font-thicken"', text):
        line = line_of(text, match.start())
        violations.append(f'[{rule}] {rel}:{line}: must not set "font-thicken" (keep Ghostty default off)')

    translucency_if = re.search(r'\bif\s+WindowTranslucency\.isEnabled\b[^{]*\{', code)
    if not translucency_if:
        violations.append(f'[{rule}] {rel}: missing `if WindowTranslucency.isEnabled` block')
        return
    brace_open = code.index('{', translucency_if.start())
    brace_end = find_matching_delimiter(code, brace_open, '{', '}')
    block = text[brace_open : brace_end if brace_end is not None else len(text)]
    if not re.search(r'withCustom\s*\(\s*"alpha-blending"\s*,\s*"native"\s*\)', block):
        violations.append(
            f'[{rule}] {rel}: `WindowTranslucency.isEnabled` block must set `alpha-blending` to `native`'
        )


def check_08_ipad_and_catalyst_ui_invariants(repo: RepoCache, violations: list[str]) -> None:
    """8. Catalyst checkbox style, UIScreen.main, idiom == .pad, focusEffect, clipboardConfirmation."""
    rule = 'ui-invariants'

    checkbox_pat = re.compile(r'\.preferredStyle\s*=\s*\.checkbox\b')
    for path in repo.swift_files('iGhostVT'):
        code = repo.swift_code(path)
        for match in checkbox_pat.finditer(code):
            line = line_of(code, match.start())
            violations.append(f'[{rule}] {repo.rel(path)}:{line}: `.preferredStyle = .checkbox` is forbidden')

    uiscreen_main = re.compile(r'\bUIScreen\s*\.\s*main\b')
    for path in repo.swift_files('iGhostVT', 'iGhostVTWidgets', 'Shared'):
        code = repo.swift_code(path)
        for match in uiscreen_main.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: `UIScreen.main` is forbidden (use window/scene screen)'
            )

    pad_idiom = re.compile(
        r'\buserInterfaceIdiom\s*(?:==|!=)\s*\.pad\b|\b\.pad\s*(?:==|!=)\s*[\w.]*userInterfaceIdiom\b'
    )
    for path in repo.swift_files('iGhostVT/Interface'):
        code = repo.swift_code(path)
        for match in pad_idiom.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: branching on `userInterfaceIdiom ==/!= .pad` in Interface/ '
                'is forbidden (use size class)'
            )

    focus_effect_pat = re.compile(r'\bfocusEffect\s*=\s*nil\b')
    for rel in (
        'iGhostVT/Backend/Session/LockableTerminalView.swift',
        'iGhostVT/Interface/Find/FindField.swift',
        'iGhostVT/Interface/Support/NewTabPicker.swift',
    ):
        path = repo.root / rel
        if not path.is_file():
            violations.append(f'[{rule}] {rel}: file is missing')
            continue
        if not focus_effect_pat.search(repo.swift_code(path)):
            violations.append(f'[{rule}] {rel}: must set `focusEffect = nil`')

    root_rel = 'iGhostVT/Interface/Main/RootView.swift'
    root_path = repo.root / root_rel
    if not root_path.is_file():
        violations.append(f'[{rule}] {root_rel}: file is missing')
    elif not re.search(r'\.clipboardConfirmation\s*\(', repo.swift_code(root_path)):
        violations.append(f'[{rule}] {root_rel}: must attach `.clipboardConfirmation(` modifier')


def check_09_keyboard_shortcuts_menu_and_drop(repo: RepoCache, violations: list[str]) -> None:
    """9. keyboardShortcut, Escape in KeyShortcuts.all, TabContextMenu observation, move-tab, drop paste."""
    rule = 'keyboard-menu-drop'

    # 9a. Forbid .keyboardShortcut(...) other than .defaultAction / .cancelAction
    allowed_shortcuts = {
        '.defaultAction',
        '.cancelAction',
        'KeyboardShortcut.defaultAction',
        'KeyboardShortcut.cancelAction',
    }
    ks_call = re.compile(r'\.keyboardShortcut\s*\(')
    for path in repo.swift_files('iGhostVT'):
        code = repo.swift_code(path)
        text = repo.swift_no_comments(path)
        for match in ks_call.finditer(code):
            open_paren = match.end() - 1
            close_end = find_matching_delimiter(code, open_paren, '(', ')')
            arg = text[open_paren + 1 : close_end - 1].strip() if close_end else ''
            if arg not in allowed_shortcuts:
                line = line_of(code, match.start())
                violations.append(
                    f'[{rule}] {repo.rel(path)}:{line}: `.keyboardShortcut({arg})` is forbidden '
                    '(only `.defaultAction` and `.cancelAction` are allowed)'
                )

    # 9b. KeyShortcuts.all must never bind Escape
    ks_rel = 'iGhostVT/Application/KeyShortcuts.swift'
    ks_path = repo.root / ks_rel
    if not ks_path.is_file():
        violations.append(f'[{rule}] {ks_rel}: file is missing')
    else:
        code = repo.swift_code(ks_path)
        text = repo.swift_no_comments(ks_path)
        all_decl = re.search(r'\bstatic\s+let\s+all\s*:\s*\[KeyShortcut\]\s*=\s*([\{\[])', code)
        if not all_decl:
            violations.append(f'[{rule}] {ks_rel}: could not locate `static let all: [KeyShortcut]`')
        else:
            open_ch = all_decl.group(1)
            close_ch = '}' if open_ch == '{' else ']'
            open_idx = all_decl.end() - 1
            close_end = find_matching_delimiter(code, open_idx, open_ch, close_ch)
            body = text[open_idx : close_end if close_end is not None else len(text)]
            esc_pat = re.compile(r'\binputEscape\b|\\u\{0*1[bB]\}|\x1b')
            for match in esc_pat.finditer(body):
                line = line_of(text, open_idx + match.start())
                violations.append(f'[{rule}] {ks_rel}:{line}: Escape must not be bound in `KeyShortcuts.all`')

    # 9c. TabContextMenu must observe TabAttributes, never TerminalTab
    menu_rel = 'iGhostVT/Interface/Support/TabContextMenu.swift'
    menu_path = repo.root / menu_rel
    if not menu_path.is_file():
        violations.append(f'[{rule}] {menu_rel}: file is missing')
    else:
        code = repo.swift_code(menu_path)
        bad_obs = re.compile(r'@ObservedObject\b[^=\n]*:\s*TerminalTab\b')
        for match in bad_obs.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {menu_rel}:{line}: must not `@ObservedObject` `TerminalTab` (observe `TabAttributes`)'
            )
        if not re.search(r'@ObservedObject\b[^=\n]*:\s*TabAttributes\b', code):
            violations.append(f'[{rule}] {menu_rel}: must observe `TabAttributes` via `@ObservedObject`')

    # 9d. NSUserActivityTypes includes wiki.qaq.ighostvt.move-tab
    plist = repo.load_plist('iGhostVT/Resources/Info.plist', violations, rule)
    if plist is not None:
        activities = plist.get('NSUserActivityTypes')
        if not isinstance(activities, list) or 'wiki.qaq.ighostvt.move-tab' not in activities:
            violations.append(
                f'[{rule}] iGhostVT/Resources/Info.plist: NSUserActivityTypes must include `wiki.qaq.ighostvt.move-tab`'
            )

    # 9e. TerminalDropDelegate uses pasteWithProtection(text:) and never .paste(text:)
    drop_rel = 'iGhostVT/Backend/Session/TerminalDropDelegate.swift'
    drop_path = repo.root / drop_rel
    if not drop_path.is_file():
        violations.append(f'[{rule}] {drop_rel}: file is missing')
    else:
        code = repo.swift_code(drop_path)
        if not re.search(r'\.pasteWithProtection\s*\(\s*text\s*:', code):
            violations.append(f'[{rule}] {drop_rel}: must call `pasteWithProtection(text:)`')
        for match in re.finditer(r'\.paste\s*\(\s*text\s*:', code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {drop_rel}:{line}: must call `pasteWithProtection(text:)`, not `.paste(text:)`'
            )


def check_10_edition_termination_and_bundle_id(repo: RepoCache, violations: list[str]) -> None:
    """10. Edition compile guard, UIBackgroundModes, GhostRemote bundle ID, termination flags."""
    rule = 'edition-and-plist'

    ghost_remote_if = re.compile(r'^\s*#(?:if|elseif)\b.*\bGHOST_REMOTE\b', re.MULTILINE)
    for path in repo.all_swift_files():
        rel = repo.rel(path)
        if rel == 'iGhostVT/Application/AppEdition.swift':
            continue
        code = repo.swift_code(path)
        for match in ghost_remote_if.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {rel}:{line}: `#if GHOST_REMOTE` is only allowed in `AppEdition.swift` (use `AppEdition.isRemoteOnly`)'
            )

    for plist_rel in ('iGhostVT/Resources/Info.plist', 'GhostRemote/Info.plist'):
        plist = repo.load_plist(plist_rel, violations, rule)
        if plist is not None and 'UIBackgroundModes' in plist:
            violations.append(f'[{rule}] {plist_rel}: `UIBackgroundModes` is forbidden')

    app_plist = repo.load_plist('iGhostVT/Resources/Info.plist', violations, rule)
    if app_plist is not None:
        if app_plist.get('NSSupportsAutomaticTermination') is not False:
            violations.append(
                f'[{rule}] iGhostVT/Resources/Info.plist: NSSupportsAutomaticTermination must be false'
            )
        if app_plist.get('NSSupportsSuddenTermination') is not False:
            violations.append(
                f'[{rule}] iGhostVT/Resources/Info.plist: NSSupportsSuddenTermination must be false'
            )

    bundle_id_pat = re.compile(r'wiki\.qaq\.GhostRemote')
    for path in repo.swift_files('iGhostVT', 'iGhostVTWidgets', 'GhostRemote'):
        text = repo.swift_no_comments(path)
        for match in bundle_id_pat.finditer(text):
            line = line_of(text, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: literal `wiki.qaq.GhostRemote` is forbidden in Swift'
            )


def check_11_logging_bootstrap_variadic_and_packaging(repo: RepoCache, violations: list[str]) -> None:
    """11. AppLog boundary, C-variadic @_silgen_name, bootstrap paths, DEBIAN mkdir, signing ID, plists/entitlements."""
    rule = 'logging-bootstrap-packaging'

    # 11a. Logger / os_log / print in iGhostVT outside AppLog.swift
    log_pat = re.compile(r'\bLogger\s*\(|\bos_log\b|(?<!\.)\bprint\s*\(|\bSwift\.print\s*\(')
    for path in repo.swift_files('iGhostVT'):
        rel = repo.rel(path)
        if rel == 'iGhostVT/Backend/Logging/AppLog.swift':
            continue
        code = repo.swift_code(path)
        for match in log_pat.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {rel}:{line}: `{match.group(0).strip()}` is forbidden outside `AppLog.swift`'
            )

    # 11b. @_silgen_name for C-variadic functions
    variadic_pat = re.compile(
        r'@_silgen_name\s*\(\s*"(ioctl|fcntl|open|openat|sysctl|syscall|printf|sprintf|snprintf|sscanf)"\s*\)'
    )
    for path in repo.all_swift_files():
        text = repo.swift_no_comments(path)
        for match in variadic_pat.finditer(text):
            line = line_of(text, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: `@_silgen_name("{match.group(1)}")` is forbidden '
                '(C-variadic ABI mismatch on arm64)'
            )

    # 11c. Literal "/var/jb" or "/rootfs" in production Swift outside dedicated bootstrap resolvers
    allowed_bootstrap = {
        'iGhostVTDaemonShared/System/RuntimeEnvironment.swift',
        'iGhostVT/Backend/Update/UpdateCheck.swift',
        'iGhostVTCLI/AppFiles.swift',
    }
    bootstrap_literal = re.compile(r'"(?:/var/jb|/rootfs)(?:/|")')
    for path in repo.swift_files(*PRODUCTION_SWIFT_ROOTS):
        rel = repo.rel(path)
        if rel in allowed_bootstrap:
            continue
        text = repo.swift_no_comments(path)
        for match in bootstrap_literal.finditer(text):
            line = line_of(text, match.start())
            violations.append(
                f'[{rule}] {rel}:{line}: hardcoded bootstrap path `{match.group(0)}` is forbidden here'
            )

    # 11d. Forbid `mkdir -p` targeting /var/mobile in Packaging/DEBIAN/*
    debian_dir = repo.root / 'Packaging/DEBIAN'
    if debian_dir.is_dir():
        for script in sorted(debian_dir.iterdir()):
            if not script.is_file():
                continue
            stripped = strip_hash_comments(repo.raw(script))
            mobile_vars: set[str] = set()
            for assign in re.finditer(r'^\s*([A-Za-z_][A-Za-z0-9_]*)=["\']?/var/mobile(?:/|["\']|\s|$)', stripped, re.MULTILINE):
                mobile_vars.add(assign.group(1))
            var_alt = ''.join(rf'|\$\{{?{re.escape(v)}\}}?' for v in sorted(mobile_vars))
            mkdir_p_mobile = re.compile(
                rf'\bmkdir\b[^\n;|&]*(?:-[A-Za-z]*p\b|--parents\b)[^\n;|&]*(?:/var/mobile\b{var_alt})'
            )
            for match in mkdir_p_mobile.finditer(stripped):
                line = line_of(stripped, match.start())
                violations.append(
                    f'[{rule}] {repo.rel(script)}:{line}: `mkdir -p` targeting `/var/mobile` leaves root-owned parents'
                )

    # 11e. Forbid hardcoded signing identity `Name (TEAMID)` across repo config/scripts/CI
    signing_id_pat = re.compile(r'[A-Za-z0-9] \([A-Z0-9]{10}\)')
    scan_targets = (
        repo.root / 'Scripts',
        repo.root / 'Makefile',
        repo.root / 'Packaging',
        repo.root / '.github',
        repo.root / 'Configuration',
    )
    for target in scan_targets:
        if not target.exists():
            continue
        files = [target] if target.is_file() else [
            p for p in sorted(target.rglob('*')) if p.is_file() and not any(part in SKIP_DIRS for part in p.parts)
        ]
        for path in files:
            try:
                content = path.read_text(encoding='utf-8')
            except UnicodeDecodeError:
                continue
            for match in signing_id_pat.finditer(content):
                line = line_of(content, match.start())
                violations.append(
                    f'[{rule}] {repo.rel(path)}:{line}: hardcoded signing identity `{match.group(0)}` is forbidden'
                )

    # 11f. LaunchDaemon and bundled Mac LaunchAgent plists
    for plist_rel in (
        'Packaging/wiki.qaq.ighostvtd.plist',
        'Packaging/macOS/wiki.qaq.ighostvtd.agent.plist',
    ):
        plist = repo.load_plist(plist_rel, violations, rule)
        if plist is None:
            continue
        if plist.get('RunAtLoad') is not True:
            violations.append(f'[{rule}] {plist_rel}: RunAtLoad must be true')
        keep_alive = plist.get('KeepAlive')
        if not isinstance(keep_alive, dict) or keep_alive.get('SuccessfulExit') is not False:
            violations.append(f'[{rule}] {plist_rel}: KeepAlive.SuccessfulExit must be false')
        mach_services = plist.get('MachServices')
        if not isinstance(mach_services, dict) or not mach_services:
            violations.append(f'[{rule}] {plist_rel}: MachServices must be a non-empty dict')

    # 11g. macOS entitlements must remain empty dicts
    for ent_rel in (
        'Packaging/macOS/iGhostVT.entitlements',
        'Packaging/macOS/iGhostVTDaemon.entitlements',
    ):
        ent = repo.load_plist(ent_rel, violations, rule)
        if ent is not None and len(ent) != 0:
            keys = ', '.join(sorted(str(k) for k in ent))
            violations.append(
                f'[{rule}] {ent_rel}: macOS entitlements must be empty (found: {keys})'
            )


def check_12_zstd_licenses_web_and_release_workflows(repo: RepoCache, violations: list[str]) -> None:
    """12. Zstd isolation, Licenses inputPaths, no lrzsz, Web/AltStore files, Release/Notarize workflows."""
    rule = 'zstd-licenses-web-release'

    # 12a. import CZstd ONLY in iGhostVTCLI/
    czstd_import = re.compile(r'\bimport\s+(?:@\w+\s+)?CZstd\b')
    for path in repo.all_swift_files():
        rel = repo.rel(path)
        if rel.startswith('iGhostVTCLI/'):
            continue
        code = repo.swift_code(path)
        for match in czstd_import.finditer(code):
            line = line_of(code, match.start())
            violations.append(f'[{rule}] {rel}:{line}: `import CZstd` is only allowed in `iGhostVTCLI/`')

    # 12b. zstd.c referenced ONLY in ighostvt-cli target in project.pbxproj; no ZSTD_MULTITHREAD define
    pbx_path = repo.root / 'iGhostVT.xcodeproj/project.pbxproj'
    if pbx_path.is_file():
        pbx = repo.raw(pbx_path)
        _check_pbxproj_zstd_and_licenses(repo, pbx, violations, rule)
    else:
        violations.append(f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: missing project file')

    zstd_c = repo.root / 'Shared/Zstd/zstd.c'
    if not zstd_c.is_file():
        violations.append(f'[{rule}] Shared/Zstd/zstd.c: missing vendored zstd source')
    else:
        zstd_text = repo.raw(zstd_c)
        for match in re.finditer(r'^\s*#\s*define\s+ZSTD_MULTITHREAD\b', zstd_text, re.MULTILINE):
            line = line_of(zstd_text, match.start())
            violations.append(f'[{rule}] Shared/Zstd/zstd.c:{line}: `ZSTD_MULTITHREAD` must not be defined')

    # Also ensure build settings don't pass -DZSTD_MULTITHREAD
    zstd_flag = re.compile(r'-DZSTD_MULTITHREAD\b|\bZSTD_MULTITHREAD\s*=')
    for cfg_path in [pbx_path] + sorted((repo.root / 'Configuration').glob('*.xcconfig')):
        if not cfg_path.is_file():
            continue
        text = repo.raw(cfg_path) if cfg_path == pbx_path else strip_xcconfig_comments(repo.raw(cfg_path))
        for match in zstd_flag.finditer(text):
            line = line_of(text, match.start())
            violations.append(f'[{rule}] {repo.rel(cfg_path)}:{line}: `ZSTD_MULTITHREAD` must remain undefined')

    # 12c. Zero lrzsz references in production sources, licenses, packaging, project, workflows, docs, scripts
    self_rel = repo.rel(Path(__file__).resolve()) if Path(__file__).resolve().is_relative_to(repo.root) else None
    excluded_lrzsz_rels = {'Scripts/check-repo-invariants.py'}
    if self_rel:
        excluded_lrzsz_rels.add(self_rel)
    lrzsz_pat = re.compile(r'lrzsz', re.IGNORECASE)
    lrzsz_roots = (
        *PRODUCTION_SWIFT_ROOTS,
        'Licenses',
        'Packaging',
        'Configuration',
        'iGhostVT.xcodeproj',
        'Scripts',
        '.github',
        'Documents',
        'Relay',
        'Makefile',
    )
    for rel_root in lrzsz_roots:
        target = repo.root / rel_root
        if not target.exists():
            continue
        paths = [target] if target.is_file() else [
            p for p in sorted(target.rglob('*')) if p.is_file() and not any(part in SKIP_DIRS for part in p.parts)
        ]
        for path in paths:
            rel = repo.rel(path)
            if rel in excluded_lrzsz_rels:
                continue
            if 'lrzsz' in rel.lower():
                violations.append(f'[{rule}] {rel}: lrzsz file/path is forbidden (GPL)')
                continue
            try:
                content = path.read_text(encoding='utf-8')
            except UnicodeDecodeError:
                continue
            for match in lrzsz_pat.finditer(content):
                line = line_of(content, match.start())
                violations.append(f'[{rule}] {rel}:{line}: `lrzsz` reference is forbidden (GPL)')

    # 12d. Documents/Web/index.html, icon.png, altstore.json
    for web_rel in ('Documents/Web/index.html', 'Documents/Web/icon.png'):
        web_path = repo.root / web_rel
        if not web_path.is_file() or web_path.stat().st_size == 0:
            violations.append(f'[{rule}] {web_rel}: required non-empty web asset is missing')

    altstore_rel = 'Documents/Web/altstore.json'
    altstore_path = repo.root / altstore_rel
    if not altstore_path.is_file():
        violations.append(f'[{rule}] {altstore_rel}: file is missing')
    else:
        try:
            altstore = json.loads(repo.raw(altstore_path))
        except ValueError as error:
            violations.append(f'[{rule}] {altstore_rel}: invalid JSON ({error})')
        else:
            apps = altstore.get('apps') if isinstance(altstore, dict) else None
            if not isinstance(apps, list) or not apps or not isinstance(apps[0], dict):
                violations.append(f'[{rule}] {altstore_rel}: `apps[0]` must be an object')
            else:
                app0 = apps[0]
                if app0.get('versions') != []:
                    violations.append(f'[{rule}] {altstore_rel}: `apps[0]["versions"]` must be `[]`')
                if 'version' in app0:
                    violations.append(f'[{rule}] {altstore_rel}: `apps[0]` must omit `version`')
                if 'downloadURL' in app0:
                    violations.append(f'[{rule}] {altstore_rel}: `apps[0]` must omit `downloadURL`')

    # 12e. Release & Notarize workflow invariants
    release_rel = '.github/workflows/release.yml'
    release_path = repo.root / release_rel
    if not release_path.is_file():
        violations.append(f'[{rule}] {release_rel}: file is missing')
    else:
        stripped = strip_hash_comments(repo.raw(release_path))
        if not re.search(r'^name:\s*(?:"Release"|\'Release\'|Release)\s*$', stripped, re.MULTILINE):
            violations.append(f'[{rule}] {release_rel}: workflow must keep `name: Release`')
        for match in re.finditer(r'\bxcodebuild\b', stripped):
            line = line_of(stripped, match.start())
            violations.append(f'[{rule}] {release_rel}:{line}: Release workflow must never run `xcodebuild`')
        for match in re.finditer(r'--generate-notes\b', stripped):
            line = line_of(stripped, match.start())
            violations.append(f'[{rule}] {release_rel}:{line}: Release workflow must never pass `--generate-notes`')

    notarize_rel = '.github/workflows/notarize.yml'
    notarize_path = repo.root / notarize_rel
    if not notarize_path.is_file():
        violations.append(f'[{rule}] {notarize_rel}: file is missing')
    else:
        stripped = strip_hash_comments(repo.raw(notarize_path))
        for match in re.finditer(r'\bxcodebuild\b', stripped):
            line = line_of(stripped, match.start())
            violations.append(f'[{rule}] {notarize_rel}:{line}: Notarize workflow must never run `xcodebuild`')


def _extract_pbx_section(pbx: str, section_name: str) -> str:
    match = re.search(
        rf'/\* Begin {re.escape(section_name)} section \*/(.*?)/\* End {re.escape(section_name)} section \*/',
        pbx,
        re.DOTALL,
    )
    return match.group(1) if match else ''


def _iter_pbx_entries(section: str) -> list[tuple[str, str]]:
    """Return `(object_id, block_body)` for top-level entries inside a pbxproj section."""
    entries: list[tuple[str, str]] = []
    pos = 0
    header = re.compile(r'([A-Fa-f0-9]{24})(?:\s*/\*[^*]*\*/)?\s*=\s*\{')
    while True:
        match = header.search(section, pos)
        if not match:
            break
        obj_id = match.group(1)
        open_brace = match.end() - 1
        end = find_matching_delimiter(section, open_brace, '{', '}')
        if end is None:
            break
        entries.append((obj_id, section[open_brace:end]))
        pos = end
    return entries


def _check_pbxproj_zstd_and_licenses(repo: RepoCache, pbx: str, violations: list[str], rule: str) -> None:
    # 1) zstd.c ONLY in ighostvt-cli target
    build_files = _extract_pbx_section(pbx, 'PBXBuildFile')
    zstd_build_file_ids = {
        obj_id for obj_id, body in _iter_pbx_entries(build_files) if 'zstd.c' in body
    }

    sources_section = _extract_pbx_section(pbx, 'PBXSourcesBuildPhase')
    zstd_source_phase_ids: set[str] = set()
    for phase_id, body in _iter_pbx_entries(sources_section):
        if any(bf_id in body for bf_id in zstd_build_file_ids) or 'zstd.c' in body:
            zstd_source_phase_ids.add(phase_id)

    targets_section = _extract_pbx_section(pbx, 'PBXNativeTarget')
    zstd_targets: list[str] = []
    for _, body in _iter_pbx_entries(targets_section):
        name_match = re.search(r'\bname\s*=\s*"?([^";\n]+)"?\s*;', body)
        target_name = name_match.group(1).strip() if name_match else '<unknown>'
        has_zstd_phase = any(pid in body for pid in zstd_source_phase_ids)
        has_zstd_sync = 'Shared/Zstd' in body
        if has_zstd_phase or has_zstd_sync:
            zstd_targets.append(target_name)

    if zstd_targets != ['ighostvt-cli']:
        violations.append(
            f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: `Shared/Zstd/zstd.c` must be referenced ONLY in '
            f'`ighostvt-cli` target (found in: {zstd_targets or ["none"]})'
        )

    # 2) Every Licenses/<dir>/ with LICENSE + notice.json listed in Collect Licenses inputPaths
    licenses_root = repo.root / 'Licenses'
    expected_license_inputs: list[str] = []
    if licenses_root.is_dir():
        for child in sorted(licenses_root.iterdir()):
            if not child.is_dir():
                continue
            if (child / 'LICENSE').is_file() and (child / 'notice.json').is_file():
                expected_license_inputs.append(f'$(SRCROOT)/Licenses/{child.name}/LICENSE')
                expected_license_inputs.append(f'$(SRCROOT)/Licenses/{child.name}/notice.json')

    shell_section = _extract_pbx_section(pbx, 'PBXShellScriptBuildPhase')
    collect_phases: list[tuple[str, str]] = []
    for phase_id, body in _iter_pbx_entries(shell_section):
        if re.search(r'\bname\s*=\s*"Collect Licenses"\s*;', body):
            collect_phases.append((phase_id, body))

    if not collect_phases:
        violations.append(
            f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: missing `Collect Licenses` build phase'
        )
    else:
        for phase_id, body in collect_phases:
            input_match = re.search(r'\binputPaths\s*=\s*\((.*?)\);', body, re.DOTALL)
            input_block = input_match.group(1) if input_match else ''
            for expected in expected_license_inputs:
                if f'"{expected}"' not in input_block:
                    violations.append(
                        f'[{rule}] iGhostVT.xcodeproj/project.pbxproj: `Collect Licenses` ({phase_id}) '
                        f'inputPaths is missing `{expected}`'
                    )


def check_13_relay_remote_and_mcp_invariants(repo: RepoCache, violations: list[str]) -> None:
    """13. Relay stdlib-only / no TLS termination / scratch image, RelaySplice.forceCancel, MCP NWListener, browser start, host mirror tabs."""
    rule = 'relay-remote-mcp'

    # 13a. Relay/go.mod has zero require directives
    gomod_rel = 'Relay/go.mod'
    gomod_path = repo.root / gomod_rel
    if not gomod_path.is_file():
        violations.append(f'[{rule}] {gomod_rel}: file is missing')
    else:
        gomod = strip_xcconfig_comments(repo.raw(gomod_path))
        for match in re.finditer(r'^\s*require\b', gomod, re.MULTILINE):
            line = line_of(gomod, match.start())
            violations.append(f'[{rule}] {gomod_rel}:{line}: Relay must use Go stdlib only (no `require` directive)')

    # 13b. Relay/**/*.go never terminates TLS
    relay_dir = repo.root / 'Relay'
    tls_terminate = re.compile(r'\btls\s*\.\s*(?:Server|Listen|LoadX509KeyPair)\b')
    if relay_dir.is_dir():
        for go_file in sorted(relay_dir.rglob('*.go')):
            stripped = strip_go(repo.raw(go_file))
            for match in tls_terminate.finditer(stripped):
                line = line_of(stripped, match.start())
                violations.append(
                    f'[{rule}] {repo.rel(go_file)}:{line}: `{match.group(0)}` is forbidden (relay must never terminate TLS)'
                )

    # 13c. Relay/Dockerfile final stage uses FROM scratch
    dockerfile_rel = 'Relay/Dockerfile'
    dockerfile_path = repo.root / dockerfile_rel
    if not dockerfile_path.is_file():
        violations.append(f'[{rule}] {dockerfile_rel}: file is missing')
    else:
        stripped = strip_hash_comments(repo.raw(dockerfile_path))
        from_lines = re.findall(r'^\s*FROM\s+(.+)$', stripped, re.IGNORECASE | re.MULTILINE)
        if not from_lines:
            violations.append(f'[{rule}] {dockerfile_rel}: missing `FROM` instruction')
        else:
            tokens = [t for t in from_lines[-1].split() if not t.startswith('--')]
            final_image = tokens[0].lower() if tokens else ''
            if final_image != 'scratch':
                violations.append(
                    f'[{rule}] {dockerfile_rel}: final stage must use `FROM scratch`, got `FROM {from_lines[-1].strip()}`'
                )

    # 13d. RelayLink.swift uses forceCancel() on splice teardown
    relay_link_rel = 'iGhostVTRemote/RelayLink.swift'
    relay_link_path = repo.root / relay_link_rel
    if not relay_link_path.is_file():
        violations.append(f'[{rule}] {relay_link_rel}: file is missing')
    else:
        code = repo.swift_code(relay_link_path)
        splice_match = re.search(r'\bclass\s+RelaySplice\b[^{]*\{', code)
        if not splice_match:
            violations.append(f'[{rule}] {relay_link_rel}: could not locate `RelaySplice`')
        else:
            open_brace = code.index('{', splice_match.start())
            end_brace = find_matching_delimiter(code, open_brace, '{', '}')
            splice_body = code[open_brace : end_brace if end_brace is not None else len(code)]
            end_fn = re.search(r'\bfunc\s+end\s*\(\s*\)\s*\{', splice_body)
            if not end_fn:
                violations.append(f'[{rule}] {relay_link_rel}: could not locate `RelaySplice.end()`')
            else:
                fn_open = splice_body.index('{', end_fn.start())
                fn_end = find_matching_delimiter(splice_body, fn_open, '{', '}')
                fn_body = splice_body[fn_open : fn_end if fn_end is not None else len(splice_body)]
                if not re.search(r'\.forceCancel\s*\(\s*\)', fn_body):
                    violations.append(
                        f'[{rule}] {relay_link_rel}: `RelaySplice.end()` must call `.forceCancel()` on teardown'
                    )
                if re.search(r'\.cancel\s*\(\s*\)', fn_body):
                    violations.append(
                        f'[{rule}] {relay_link_rel}: `RelaySplice.end()` must use `.forceCancel()`, not graceful `.cancel()`'
                    )

    # 13e. iGhostVTMCP/HTTPServer.swift must not set requiredLocalEndpoint
    http_rel = 'iGhostVTMCP/HTTPServer.swift'
    http_path = repo.root / http_rel
    if not http_path.is_file():
        violations.append(f'[{rule}] {http_rel}: file is missing')
    else:
        code = repo.swift_code(http_path)
        for match in re.finditer(r'\brequiredLocalEndpoint\b', code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {http_rel}:{line}: `requiredLocalEndpoint` must not be set on `NWListener` parameters'
            )

    # 13f. RemoteHostDirectory.shared.start( is not called outside RemoteAccessView / MacRemotePane / RemoteHostDirectory
    allowed_start_files = {
        'iGhostVT/Interface/Settings/Remote/RemoteAccessView.swift',
        'iGhostVT/Interface/Settings/Mac/MacRemotePane.swift',
        'iGhostVT/Backend/Remote/RemoteHostDirectory.swift',
    }
    direct_start = re.compile(r'\bRemoteHostDirectory\s*\.\s*shared\s*\.\s*start\s*\(')
    for path in repo.all_swift_files():
        rel = repo.rel(path)
        if rel in allowed_start_files:
            continue
        code = repo.swift_code(path)
        for match in direct_start.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {rel}:{line}: `RemoteHostDirectory.shared.start(` is forbidden outside '
                'RemoteAccessView / RemoteHostDirectory (use `startIfPaired()`)'
            )

    # 13g. A host's tab mirroring a device's session closes if that session is gone when it attaches:
    # the device can end it first, and a tab that reopened would leave a shell nobody asked for. Tabs
    # adopted from the watcher always mirror; tabs resumed at launch mirror the sessions a device holds.
    tab_manager_rel = 'iGhostVT/Backend/Session/TabManager.swift'
    tab_manager_path = repo.root / tab_manager_rel
    mirror_rules = (
        ('adoptHeldSession', r'\bclosesIfSessionIsGone\s*:\s*true\b', '`closesIfSessionIsGone: true`'),
        ('resumeLeftovers', r'\bclosesIfSessionIsGone\s*:\s*\$0\.holder\s*!=\s*nil\s*\)', '`closesIfSessionIsGone: $0.holder != nil`'),
    )
    if not tab_manager_path.is_file():
        violations.append(f'[{rule}] {tab_manager_rel}: file is missing')
    else:
        code = repo.swift_code(tab_manager_path)
        for name, required, spelled in mirror_rules:
            fn = re.search(rf'\bfunc\s+{name}\s*\([^)]*\)\s*\{{', code)
            if not fn:
                violations.append(f'[{rule}] {tab_manager_rel}: could not locate `{name}`')
                continue
            fn_open = code.index('{', fn.start())
            fn_end = find_matching_delimiter(code, fn_open, '{', '}')
            fn_body = code[fn_open : fn_end if fn_end is not None else len(code)]
            if not re.search(required, fn_body):
                violations.append(
                    f'[{rule}] {tab_manager_rel}:{line_of(code, fn.start())}: `{name}` must make its tabs with {spelled}, '
                    'or a device session ended before its tab attaches leaves a fresh shell'
                )


def check_14_ablation_failure_mode_guards(repo: RepoCache, violations: list[str]) -> None:
    """Guard recurring failure modes observed across the blinded ablation eval."""
    rule = '14-ablation-guards'

    # 14a. Forbid wrapping subtraction (`&-`) on monotonic uptimeNanoseconds in production Swift.
    wrapping_uptime = re.compile(r'\buptimeNanoseconds\s*&-')
    for path in repo.all_swift_files():
        code = repo.swift_code(path)
        for match in wrapping_uptime.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: use saturating `elapsedNanoseconds(since:)` instead of wrapping `uptimeNanoseconds &-`'
            )

    # 14b. Forbid calling `t.Fatal` / `t.Fatalf` / `t.FailNow` inside `go func(` goroutines in Go tests.
    go_func_start = re.compile(r'\bgo\s+func\s*\([^)]*\)\s*\{')
    fatal_call = re.compile(r'\b[a-zA-Z_][a-zA-Z0-9_]*\.(?:Fatal|Fatalf|FailNow)\s*\(')
    relay_dir = repo.root / 'Relay'
    if relay_dir.is_dir():
        for path in sorted(relay_dir.rglob('*_test.go')):
            text = path.read_text(encoding='utf-8', errors='replace')
            for m in go_func_start.finditer(text):
                # Walk balanced braces for this goroutine literal
                depth = 1
                i = m.end()
                n = len(text)
                while i < n and depth > 0:
                    ch = text[i]
                    if ch == '{':
                        depth += 1
                    elif ch == '}':
                        depth -= 1
                    i += 1
                body = text[m.end() : max(m.end(), i - 1)]
                for fm in fatal_call.finditer(body):
                    line = line_of(text, m.end() + fm.start())
                    violations.append(
                        f'[{rule}] {repo.rel(path)}:{line}: never call `t.Fatal`/`t.Fatalf`/`t.FailNow` inside a spawned goroutine (report errors via channel/mutex to the test goroutine)'
                    )

    # 14c. A harness listener on a port the system picks can refuse the harness's own dials.
    any_port = r'(?:NWEndpoint\.Port)?\.any\b'
    system_picked_port = re.compile(
        rf'\bon:\s*(?:{any_port}|0\b)'
        rf'|\bNWEndpoint\.Port\s*=\s*{any_port}'
        rf'|\brequiredLocalEndpoint\s*=(?!=)[^\n]*(?:\bport:|\?\?)\s*{any_port}'
    )
    for path in repo.all_swift_files():
        if not repo.rel(path).startswith('Tests/'):
            continue
        code = repo.swift_code(path)
        for match in system_picked_port.finditer(code):
            line = line_of(code, match.start())
            violations.append(
                f'[{rule}] {repo.rel(path)}:{line}: listen on `ListenerPort.free()` (Tests/Common), not on a port the system picks'
            )


CHECKS = (
    check_01_no_project_generators,
    check_02_remote_spm_and_build_settings,
    check_03_process_spawning_boundary,
    check_04_daemon_jetsam_and_no_foundation,
    check_05_no_super_presses_in_swiftui_views,
    check_06_touch_menu_localization,
    check_07_ghostty_config_invariants,
    check_08_ipad_and_catalyst_ui_invariants,
    check_09_keyboard_shortcuts_menu_and_drop,
    check_10_edition_termination_and_bundle_id,
    check_11_logging_bootstrap_variadic_and_packaging,
    check_12_zstd_licenses_web_and_release_workflows,
    check_13_relay_remote_and_mcp_invariants,
    check_14_ablation_failure_mode_guards,
)


def main(argv: list[str]) -> int:
    if len(argv) > 2:
        print('usage: check-repo-invariants.py [repo-root]', file=sys.stderr)
        return 66
    root = Path(argv[1]).resolve() if len(argv) == 2 else Path(__file__).resolve().parent.parent
    if not root.is_dir():
        print(f'error: repository root does not exist: {root}', file=sys.stderr)
        return 66

    started = time.monotonic()
    repo = RepoCache(root)
    violations: list[str] = []
    for check in CHECKS:
        check(repo, violations)
    elapsed_ms = (time.monotonic() - started) * 1000

    if violations:
        print(f'error: {len(violations)} repository invariant violation(s) found:', file=sys.stderr)
        for item in violations:
            print(f'  {item}', file=sys.stderr)
        return 65

    print(f'ok: all {len(CHECKS)} repository invariant groups passed ({elapsed_ms:.0f} ms)')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
