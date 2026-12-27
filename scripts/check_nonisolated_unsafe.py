#!/usr/bin/env python3
"""Check Swift sources for unjustified `nonisolated(unsafe)` usages.

Mirrors the `nonisolated_unsafe_justification` custom rule in `.swiftlint.yml`
for environments where SourceKit is unavailable (such as Linux `swiftlint-static`
in CI) as well as local runs via `scripts/lint.sh`.

Ignores Swift `//` line comments (including `///` doc comments), nested
`/* ... */` block comments (including `/** ... */` doc comments), and
single-line, multiline, or raw (`#"..."#`, `#\"\"\"...\"\"\"#`) string literals.
"""

from __future__ import annotations

import pathlib
import re
import sys

DEFAULT_SOURCE_ROOTS = (
    "EscapeMint",
    "EscapeMintWidget",
    "Shared",
    "EscapeMintTests",
    "EscapeMintUITests",
)

NONISOLATED_UNSAFE_RE = re.compile(r"nonisolated\(unsafe\)")


def _scan_swift_source(text: str) -> tuple[str, dict[int, int]]:
    """Return (code_only_text, line_comment_cols).

    `code_only_text` has the same line structure and column positions as `text`,
    with characters inside comments and string literals replaced by spaces.
    `line_comment_cols` maps 1-based line numbers to the 0-based column where a
    `//` line comment begins on that line.
    """
    n = len(text)
    out: list[str] = []
    line_comment_cols: dict[int, int] = {}

    # State stack entries:
    #   ("code",)                       - top-level Swift code
    #   ("interp", paren_depth)         - inside string interpolation \(...)
    #   ("string", hashes, multiline)   - inside a Swift string literal
    stack: list[tuple] = [("code",)]

    i = 0
    lineno = 1
    col = 0

    def emit(ch: str, keep: bool) -> None:
        nonlocal lineno, col
        if ch == "\n":
            out.append("\n")
            lineno += 1
            col = 0
        else:
            out.append(ch if keep else " ")
            col += 1

    while i < n:
        state = stack[-1]
        kind = state[0]

        if kind in ("code", "interp"):
            ch = text[i]

            # Single-line comment: // ... (includes /// doc comments)
            if ch == "/" and i + 1 < n and text[i + 1] == "/":
                if lineno not in line_comment_cols:
                    line_comment_cols[lineno] = col
                while i < n and text[i] != "\n":
                    emit(text[i], False)
                    i += 1
                continue

            # Nested block comment: /* ... */ (includes /** ... */ doc comments)
            if ch == "/" and i + 1 < n and text[i + 1] == "*":
                depth = 1
                emit(text[i], False)
                emit(text[i + 1], False)
                i += 2
                while i < n and depth > 0:
                    if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                        depth += 1
                        emit(text[i], False)
                        emit(text[i + 1], False)
                        i += 2
                    elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                        depth -= 1
                        emit(text[i], False)
                        emit(text[i + 1], False)
                        i += 2
                    else:
                        emit(text[i], False)
                        i += 1
                continue

            # Raw string literal (#"..."#, #"""..."""#, etc.) or regular string literal
            if ch == "#" or ch == '"':
                hashes = 0
                j = i
                while j < n and text[j] == "#":
                    hashes += 1
                    j += 1
                if j < n and text[j] == '"':
                    is_multiline = text.startswith('"""', j)
                    delim_len = hashes + (3 if is_multiline else 1)
                    for k in range(i, i + delim_len):
                        emit(text[k], False)
                    i += delim_len
                    stack.append(("string", hashes, is_multiline))
                    continue
                # Not a string literal (e.g. #if, #available, #Preview)
                for k in range(i, j):
                    emit(text[k], True)
                i = j
                continue

            # Track balanced parentheses when inside string interpolation \(...)
            if kind == "interp":
                paren_depth = state[1]
                if ch == "(":
                    stack[-1] = ("interp", paren_depth + 1)
                    emit(ch, True)
                    i += 1
                    continue
                if ch == ")":
                    emit(ch, False if paren_depth == 1 else True)
                    i += 1
                    if paren_depth == 1:
                        stack.pop()
                    else:
                        stack[-1] = ("interp", paren_depth - 1)
                    continue

            emit(ch, True)
            i += 1
            continue

        # Inside a string literal
        _, hashes, is_multiline = state
        ch = text[i]

        # Escape sequence: \ followed by `hashes` '#' characters
        if ch == "\\":
            if hashes == 0 or text.startswith("#" * hashes, i + 1):
                esc_end = i + 1 + hashes
                if esc_end < n and text[esc_end] == "(":
                    # Start string interpolation
                    for k in range(i, esc_end + 1):
                        emit(text[k], False)
                    i = esc_end + 1
                    stack.append(("interp", 1))
                    continue
                # Escaped character (or escaped newline)
                consume_end = min(esc_end + 1, n)
                for k in range(i, consume_end):
                    emit(text[k], False)
                i = consume_end
                continue
            # Literal backslash in raw string (not followed by required `#` count)
            emit(ch, False)
            i += 1
            continue

        # Closing delimiter
        if is_multiline:
            if text.startswith('"""', i) and (
                hashes == 0 or text.startswith("#" * hashes, i + 3)
            ):
                delim_len = 3 + hashes
                for k in range(i, i + delim_len):
                    emit(text[k], False)
                i += delim_len
                stack.pop()
                continue
        else:
            if ch == '"' and (hashes == 0 or text.startswith("#" * hashes, i + 1)):
                delim_len = 1 + hashes
                for k in range(i, i + delim_len):
                    emit(text[k], False)
                i += delim_len
                stack.pop()
                continue
            # Unterminated single-line string should not swallow subsequent lines
            if ch == "\n":
                emit(ch, False)
                i += 1
                stack.pop()
                continue

        emit(ch, False)
        i += 1

    return "".join(out), line_comment_cols


def check_file(path: pathlib.Path, display_path: str | None = None) -> list[str]:
    """Return a list of violation messages for a single Swift file."""
    text = path.read_text(encoding="utf-8")
    code_only, line_comment_cols = _scan_swift_source(text)
    label = display_path if display_path is not None else str(path)
    violations: list[str] = []

    for lineno, line in enumerate(code_only.splitlines(), 1):
        comment_col = line_comment_cols.get(lineno)
        for match in NONISOLATED_UNSAFE_RE.finditer(line):
            if comment_col is None or comment_col < match.end():
                violations.append(
                    f"{label}:{lineno}: error: nonisolated(unsafe) must include "
                    "a trailing // justification comment"
                )
                break

    return violations


def collect_swift_files(targets: list[pathlib.Path]) -> list[pathlib.Path]:
    """Collect sorted `.swift` files from the given file or directory targets."""
    files: list[pathlib.Path] = []
    for target in targets:
        if target.is_file():
            files.append(target)
        elif target.is_dir():
            files.extend(sorted(target.rglob("*.swift")))
    return files


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    repo_root = pathlib.Path(__file__).resolve().parent.parent

    if args:
        targets = [pathlib.Path(arg) for arg in args]
        base_dir: pathlib.Path | None = None
    else:
        targets = [repo_root / root for root in DEFAULT_SOURCE_ROOTS]
        base_dir = repo_root

    violations: list[str] = []
    for swift_file in collect_swift_files(targets):
        display_path: str | None = None
        if base_dir is not None:
            try:
                display_path = str(swift_file.relative_to(base_dir))
            except ValueError:
                display_path = str(swift_file)
        violations.extend(check_file(swift_file, display_path))

    if violations:
        print("\n".join(violations), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
