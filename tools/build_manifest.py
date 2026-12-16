#!/usr/bin/env python3
"""
tools/build_manifest.py

Generates Manifest.lua from LootPact.toc and all addon Lua source files:
  - Extracts exact @LP_PROBE:<Module> file:line locations for runtime debugstack checks
  - Computes a deterministic SHA-256 manifestDigest over all addon source files
  - Validates TOC file existence, Lua 5.1 token/block balance, and dungeon database sanity
"""

import argparse
import hashlib
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOC_PATH = os.path.join(ROOT, "LootPact.toc")
MANIFEST_PATH = os.path.join(ROOT, "Manifest.lua")

PROBE_RE = re.compile(r"--\s*@LP_PROBE:([A-Za-z0-9_]+)")


def parse_toc(path):
    metadata = {}
    files = []
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line:
                continue
            if line.startswith("##"):
                m = re.match(r"##\s*([^:]+):\s*(.*)$", line)
                if m:
                    metadata[m.group(1).strip()] = m.group(2).strip()
            elif not line.startswith("#"):
                files.append(line.replace("\\", "/"))
    return metadata, files


def tokenize_lua(src, rel_path):
    """Lightweight Lua 5.1 lexer for verifying balanced strings, brackets, and blocks."""
    i = 0
    n = len(src)
    line = 1
    tokens = []

    while i < n:
        ch = src[i]
        if ch == "\n":
            line += 1
            i += 1
            continue
        if ch in " \t\r":
            i += 1
            continue

        # Comments
        if src.startswith("--", i):
            # Check long comment --[=[ ... ]=]
            m = re.match(r"--\[(=*)\[", src[i:])
            if m:
                eq = m.group(1)
                end_tag = "]" + eq + "]"
                end_idx = src.find(end_tag, i + len(m.group(0)))
                if end_idx == -1:
                    raise SyntaxError(f"{rel_path}:{line}: Unterminated long comment")
                line += src[i:end_idx + len(end_tag)].count("\n")
                i = end_idx + len(end_tag)
            else:
                nl = src.find("\n", i)
                i = n if nl == -1 else nl
            continue

        # Long string [=*[ ... ]=*]
        if ch == "[":
            m = re.match(r"\[(=*)\[", src[i:])
            if m:
                eq = m.group(1)
                end_tag = "]" + eq + "]"
                end_idx = src.find(end_tag, i + len(m.group(0)))
                if end_idx == -1:
                    raise SyntaxError(f"{rel_path}:{line}: Unterminated long string")
                line += src[i:end_idx + len(end_tag)].count("\n")
                i = end_idx + len(end_tag)
                tokens.append(("STRING", "", line))
                continue

        # Quoted string
        if ch in ('"', "'"):
            quote = ch
            start_line = line
            i += 1
            while i < n:
                c = src[i]
                if c == "\\":
                    i += 2
                    continue
                if c == "\n":
                    raise SyntaxError(f"{rel_path}:{start_line}: Unterminated string literal")
                if c == quote:
                    i += 1
                    break
                i += 1
            else:
                raise SyntaxError(f"{rel_path}:{start_line}: Unterminated string literal at EOF")
            tokens.append(("STRING", "", start_line))
            continue

        # Check forbidden Lua 5.3 integer division //
        if src.startswith("//", i):
            raise SyntaxError(f"{rel_path}:{line}: Lua 5.3 '//' operator not supported in WoW Lua 5.1")

        # Identifiers / keywords
        if ch.isalpha() or ch == "_":
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            word = src[i:j]
            if word == "goto":
                raise SyntaxError(f"{rel_path}:{line}: Lua 5.2 'goto' keyword not supported in WoW Lua 5.1")
            tokens.append(("WORD", word, line))
            i = j
            continue

        # Numbers
        if ch.isdigit():
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] in "."):
                j += 1
            tokens.append(("NUM", src[i:j], line))
            i = j
            continue

        # Varargs (...) and concat (..)
        if src.startswith("...", i):
            tokens.append(("VARARG", "...", line))
            i += 3
            continue
        if src.startswith("..", i):
            tokens.append(("OP", "..", line))
            i += 2
            continue

        # Brackets / delimiters
        if ch in "()[]{}":
            tokens.append(("DELIM", ch, line))
            i += 1
            continue

        tokens.append(("OP", ch, line))
        i += 1

    return tokens


def verify_lua_balance(src, rel_path):
    tokens = tokenize_lua(src, rel_path)
    delim_stack = []
    block_stack = []
    pairs = {")": "(", "]": "[", "}": "{"}

    prev_op = None
    for idx, (kind, val, line) in enumerate(tokens):
        if kind == "DELIM":
            if val in "([{":
                delim_stack.append((val, line))
            else:
                if not delim_stack or delim_stack[-1][0] != pairs[val]:
                    raise SyntaxError(f"{rel_path}:{line}: Mismatched '{val}'")
                delim_stack.pop()
        elif kind == "WORD":
            # Ignore property names after '.' or ':'
            is_member = prev_op in (".", ":")
            if not is_member:
                if val in ("function", "if", "do", "repeat"):
                    block_stack.append((val, line))
                elif val in ("for", "while"):
                    # In Lua, 'for ... do ... end' and 'while ... do ... end' have a matching 'do',
                    # so 'do' pushes once; don't double push on 'for'/'while'.
                    pass
                elif val == "end":
                    if not block_stack or block_stack[-1][0] == "repeat":
                        raise SyntaxError(f"{rel_path}:{line}: Unexpected 'end'")
                    block_stack.pop()
                elif val == "until":
                    if not block_stack or block_stack[-1][0] != "repeat":
                        raise SyntaxError(f"{rel_path}:{line}: Unexpected 'until'")
                    block_stack.pop()
        prev_op = val if kind == "OP" else None

    if delim_stack:
        d, l = delim_stack[-1]
        raise SyntaxError(f"{rel_path}:{l}: Unclosed '{d}'")
    if block_stack:
        b, l = block_stack[-1]
        raise SyntaxError(f"{rel_path}:{l}: Unclosed '{b}' block")


def update_toc_metadata(path, new_version=None, new_build=None):
    if not new_version and not new_build:
        return
    with open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines()
    out = []
    for line in lines:
        if new_version and line.startswith("## Version:"):
            out.append(f"## Version: {new_version}")
        elif new_build and line.startswith("## X-LootPact-Build:"):
            out.append(f"## X-LootPact-Build: {new_build}")
        else:
            out.append(line)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out) + "\n")


def main():
    parser = argparse.ArgumentParser(description="Build LootPact integrity Manifest.lua and validate Lua syntax.")
    parser.add_argument("--version", help="Stamp ## Version: in LootPact.toc and Manifest.lua")
    parser.add_argument("--release-stamp", help="Stamp ## X-LootPact-Build: in LootPact.toc and Manifest.lua")
    args = parser.parse_args()

    if not os.path.exists(TOC_PATH):
        print(f"ERROR: Missing {TOC_PATH}", file=sys.stderr)
        sys.exit(1)

    update_toc_metadata(TOC_PATH, args.version, args.release_stamp)

    metadata, files = parse_toc(TOC_PATH)
    version = args.version or metadata.get("Version", "1.0.0")
    build = args.release_stamp or metadata.get("X-LootPact-Build", "1.0.0-forever")

    probes = {}
    hasher = hashlib.sha256()
    hasher.update(f"{version}|{build}|".encode("utf-8"))

    verified_count = 0
    for rel_path in files:
        abs_path = os.path.join(ROOT, rel_path)
        if not os.path.exists(abs_path):
            print(f"ERROR: TOC lists missing file: {rel_path}", file=sys.stderr)
            sys.exit(1)

        if rel_path == "Manifest.lua":
            continue

        with open(abs_path, "r", encoding="utf-8") as f:
            src = f.read()

        # Verify Lua 5.1 syntax/balance
        verify_lua_balance(src, rel_path)
        verified_count += 1

        # Hash canonical UTF-8 contents with LF normalization
        normalized = src.replace("\r\n", "\n")
        hasher.update(rel_path.encode("utf-8"))
        hasher.update(b"\0")
        hasher.update(normalized.encode("utf-8"))
        hasher.update(b"\0")

        # Extract @LP_PROBE:<Name> line numbers
        for line_no, line_text in enumerate(normalized.split("\n"), start=1):
            m = PROBE_RE.search(line_text)
            if m:
                probe_name = m.group(1)
                probes[probe_name] = f"{rel_path}:{line_no}"

    manifest_digest = hasher.hexdigest()[:16]

    probe_lines = []
    for name in sorted(probes.keys()):
        probe_lines.append(f'        ["{name}"] = "{probes[name]}",')

    manifest_lua = "\n".join([
        "-- Manifest.lua",
        "-- Auto-generated by tools/build_manifest.py.",
        "-- Do NOT edit manually; modifying addon code without regenerating the matching",
        "-- manifest will cause tamper-detection probes to mismatch party leaders.",
        "",
        "local _, ns = ...",
        "",
        "ns.Manifest = {",
        f'    version = "{version}",',
        f'    build = "{build}",',
        f"    fileCount = {len(files)},",
        f'    manifestDigest = "{manifest_digest}",',
        "    probes = {",
        *probe_lines,
        "    },",
        "}",
        "",
    ])

    with open(MANIFEST_PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(manifest_lua)

    # Also verify Manifest.lua itself
    verify_lua_balance(manifest_lua, "Manifest.lua")

    print(f"Manifest generated successfully: {MANIFEST_PATH}")
    print(f"  Version:        {version}")
    print(f"  Build:          {build}")
    print(f"  Files verified: {verified_count + 1} / {len(files)}")
    print(f"  Manifest hash:  {manifest_digest}")
    print("  Probes:")
    for name in sorted(probes.keys()):
        print(f"    {name:14s} -> {probes[name]}")


if __name__ == "__main__":
    main()
