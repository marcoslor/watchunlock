#!/usr/bin/env bash
# check-rules.sh — the AGENTS.md rules a script can see, checked on the lines
# this change adds or changes: the work tree and index against a base ref
# (default main). Legacy lines never fail; --all lists them as counts.
#
#   scripts/check-rules.sh [--base REF] [--all]
#
# Every finding prints `path:line: RULE-ID message`. REVIEW findings (R-SUPP-1,
# R-CHECK-1) need the reviewer's sign-off and do not fail the check. Exit 1 on a
# failure, 0 otherwise. Python 3.9 stdlib only; run from any directory in the
# checkout.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    echo "check-rules: not in a git checkout" >&2
    exit 2
}
cd "$ROOT" || exit 2

exec python3 - "$@" <<'PY'
import argparse
import json
import os
import re
import subprocess
import sys

REVIEW_RULES = {"R-SUPP-1", "R-CHECK-1"}
RULE_ORDER = ["R-SWIFT-1", "R-SWIFT-2", "R-SWIFT-3", "R-SWIFT-4", "R-SWIFT-5",
              "R-TEST-1", "R-KEY-2", "R-KEY-3", "R-AGENT-1", "R-PRIV-1", "R-AUTH-1", "R-SUPP-1", "R-CHECK-1"]
TEXT_EXT = (".swift", ".kt", ".kts", ".java", ".sh", ".json", ".md", ".py", ".plist")

# Where the code lives. Change these, not the rules, when the layout moves.
MAC_SRC = ("smartcard-poc/Sources/", "smartcard-poc/Agent/AgentSources/", "macos/Sources/")
MAC_TESTS = ("smartcard-poc/Tests/", "macos/Tests/")
WATCH_SRC = ("watch-app/app/src/main/",)
WATCH_TESTS = ("watch-app/app/src/test/", "watch-app/app/src/androidTest/")
CODE_ROOTS = ("smartcard-poc/", "watch-app/", "macos/", "scripts/")
MISSING = object()

FINDINGS = []      # (path, line, rule, message)
TEXT_CACHE = {}


def die(message, code=2):
    print("check-rules: " + message, file=sys.stderr)
    sys.exit(code)


def git(*args):
    proc = subprocess.run(["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8", errors="replace")
    return proc.returncode, proc.stdout


def read_text(path):
    if path not in TEXT_CACHE:
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                TEXT_CACHE[path] = fh.read()
        except OSError:
            TEXT_CACHE[path] = None
    return TEXT_CACHE[path]


def lines_of(text):
    return text.split("\n") if text is not None else []


def add(path, line, rule, message):
    FINDINGS.append((path, line, rule, message))


def split_code(line):
    """(code, comment) of one line; a // inside a string literal is not a comment."""
    in_str = False
    i = 0
    while i < len(line):
        c = line[i]
        if in_str:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        elif line.startswith("//", i):
            return line[:i], line[i:]
        i += 1
    return line, ""


def escaped(comment, key):
    """True when the comment carries `// <key> <non-empty reason>`, e.g. `// gcd: ...`."""
    return re.search(r"//\s*" + re.escape(key) + r"\s*\S", comment) is not None


# --- changed lines -----------------------------------------------------------

HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")


def parse_diff(text):
    """path -> {"added": {line: text}, "removed": [(line, text)], "hunks": [...]}."""
    files = {}
    cur = None
    hunk = None
    new_no = 0
    for raw in text.split("\n"):
        if raw.startswith("diff --git "):
            cur = files.setdefault(raw.rsplit(" b/", 1)[-1],
                                   {"added": {}, "removed": [], "hunks": []})
            hunk = None
            continue
        if cur is None:
            continue
        m = HUNK.match(raw)
        if m:
            count = int(m.group(2)) if m.group(2) is not None else 1
            # A pure deletion (+c,0) names the line before the gap.
            new_no = int(m.group(1)) + (1 if count == 0 else 0)
            hunk = {"added": [], "removed": []}
            cur["hunks"].append(hunk)
            continue
        if hunk is None:
            continue
        if raw.startswith("+"):
            cur["added"][new_no] = raw[1:]
            hunk["added"].append((new_no, raw[1:]))
            new_no += 1
        elif raw.startswith("-"):
            cur["removed"].append((new_no, raw[1:]))
            hunk["removed"].append((new_no, raw[1:]))
    return files


def whole_file(path):
    lines = lines_of(read_text(path))
    added = {i: t for i, t in enumerate(lines, 1)}
    return {"added": added, "removed": [], "hunks": [
        {"added": sorted(added.items()), "removed": []}]}


def changed_files(base):
    rc, diff = git("diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", base, "--")
    if rc:
        die("git diff against %s failed" % base)
    files = parse_diff(diff)
    _, others = git("ls-files", "--others", "--exclude-standard")
    for path in others.splitlines():
        if path.endswith(TEXT_EXT):
            files[path] = whole_file(path)
    return files


def all_files():
    _, out = git("ls-files")
    files = {}
    for path in out.splitlines():
        if path.startswith(CODE_ROOTS + ("docs/",)) \
                and path.endswith(TEXT_EXT) and os.path.isfile(path):
            files[path] = whole_file(path)
    return files


def git_show(base, path):
    rc, out = git("show", "%s:%s" % (base, path))
    return out if rc == 0 else None


# --- code rules --------------------------------------------------------------

SWIFT_SOURCE_RULES = [
    ("R-SWIFT-1", re.compile(r"\bGeometryReader\b"),
     "GeometryReader: lay out from the proposal in a custom Layout", None),
    ("R-SWIFT-2", re.compile(r"\bAnyView\b"),
     "AnyView: use a concrete view type or @ViewBuilder", None),
    ("R-SWIFT-3", re.compile(r"\bDispatchQueue\b|\bDispatchWorkItem\b|\basyncAfter\b"),
     "new GCD: use async/await or an actor (or // gcd: <reason>)", "gcd:"),
    ("R-SWIFT-4", re.compile(r"\btry!|\bas!|\bfatalError\("),
     "force try/cast or fatalError: handle the failure (or // unrecoverable: <reason>)",
     "unrecoverable:"),
    ("R-SWIFT-5", re.compile(r"\bObservableObject\b|@Published\b|@StateObject\b"),
     "ObservableObject, @Published or @StateObject: use @Observable with @MainActor", None),
]


def check_swift_source(path, added):
    if not (path.startswith(MAC_SRC) and path.endswith(".swift")):
        return
    for n, text in sorted(added.items()):
        code, comment = split_code(text)
        for rule, rx, message, esc in SWIFT_SOURCE_RULES:
            if rx.search(code) and not (esc and escaped(comment, esc)):
                add(path, n, rule, message)


TEST_SLEEP = re.compile(r"\bsleep\(|\busleep\(|\bThread\.sleep\b|\bTask\.sleep\b")


def check_swift_tests(path, added):
    if not (path.startswith(MAC_TESTS) and path.endswith(".swift")):
        return
    for n, text in sorted(added.items()):
        code, comment = split_code(text)
        if TEST_SLEEP.search(code) and not escaped(comment, "real-time:"):
            add(path, n, "R-TEST-1",
                "wall-clock sleep in a test (or // real-time: <reason>)")


def virtual_lines(lines):
    """1-based line numbers inside a runTest { } block, where delay() is virtual time."""
    virtual = set()
    stack = []
    depth = 0
    for n, text in enumerate(lines, 1):
        code, _ = split_code(text)
        opens = "runTest" in code
        if stack or opens:
            virtual.add(n)
        pending = opens
        for ch in code:
            if ch == "{":
                depth += 1
                if pending:
                    stack.append(depth)
                    pending = False
            elif ch == "}":
                if stack and stack[-1] == depth:
                    stack.pop()
                depth -= 1
    return virtual


def check_kotlin_tests(path, added, lines):
    if not (path.startswith(WATCH_TESTS) and path.endswith(".kt")):
        return
    virtual = virtual_lines(lines)
    for n, text in sorted(added.items()):
        code, comment = split_code(text)
        if re.search(r"\bThread\.sleep\(", code) and not escaped(comment, "real-time:"):
            add(path, n, "R-TEST-1", "wall-clock sleep in a test (or // real-time: <reason>)")
        if re.search(r"\bdelay\(", code) and n not in virtual \
                and not escaped(comment, "real-time:"):
            add(path, n, "R-TEST-1",
                "delay() outside runTest: virtual time needs runTest (or // real-time: <reason>)")


# Names that carry a person's data (names of people, Macs and watches, paths,
# text). "macName" and "watchName" end in "name", so they are caught.
SENSITIVE = {"title", "text", "body", "filename", "path", "url", "message", "name",
             "nickname", "label", "user", "username", "account", "email"}

# What a public interpolation may carry (AGENTS.md "Logs"): an id, a count, a
# size, a duration, a state, a code, a message kind, an RSSI or a package name. Anything else is a person's value — a phone or app name, a
# notification text, a media title, a file name — and must be private. The
# check is the value's last word, so "error.code" and "png.count" pass and
# "url.lastPathComponent" or "phone.name" do not.
SAFE_PUBLIC = {"id", "ids", "count", "counts", "size", "sizes", "bytes", "length", "ms",
               "seconds", "duration", "dpi", "code", "codes", "index", "kind", "mode",
               "phase", "state", "states", "stream", "streams", "version", "width",
               "height", "px", "fps", "rate", "scale", "ok", "enabled", "port", "total",
               "attempts", "frames", "replies", "level", "package", "packages", "pkg",
               "pkgs", "t", "type", "tag", "step", "steps", "percent", "fraction",
               "progress", "milliseconds", "micros", "nanos", "uptime", "timestamp",
               "elapsed", "remaining", "retries", "failures", "successes", "n", "max",
               "min", "cap", "limit", "identifier", "volume", "volumemax", "battery",
               "charging", "locked", "dnd", "ringer", "screen", "secure", "panel",
               "x", "y", "w", "h", "dx", "dy", "orientation", "fullscreen",
               "mime", "rawvalue", "pid", "status", "format", "luma", "granted",
               "paused", "changed", "sp", "on", "off", "command", "source",
               "resume", "offset", "position", "rssi", "dbm", "threshold", "margin",
               "reason", "reasons", "gate", "gates", "decision", "allowed", "attempt"}
SAFE_PREFIX = ("is", "has", "can", "should", "does", "was")
SWIFT_PRIVACY = re.compile(r",\s*privacy:\s*\.[a-z]+")
KT_PRIVACY = re.compile(r"privacy: .(?:private|sensitive)")
LOG_CALL = re.compile(r"\.(?:debug|info|notice|warning|error|fault|trace)\(|\bprint\(|"
                      r"\bos_log\(|\bNSLog\(|\bLog\.[vdiwe]\(")
SWIFT_INTERP = re.compile(r"\\\((?:[^()]|\([^()]*\))*\)")
KT_INTERP = re.compile(r"\$\{([^}]*)\}|\$([A-Za-z_]\w*)")
PRIVATE_ARG = re.compile(r"privacy:\s*\.(?:private|sensitive)\b")
CAMEL = re.compile(r"[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+")


def sensitive_names(expr):
    names = []
    for ident in re.findall(r"[A-Za-z_]\w*", expr):
        parts = CAMEL.findall(ident)
        last = parts[-1].lower() if parts else ident.lower()
        if ident.lower() in SENSITIVE or last in SENSITIVE:
            names.append(ident)
    return names


def public_value(expr):
    """True when a public interpolation is provably not a person's value."""
    expr = SWIFT_PRIVACY.sub("", expr).strip()
    # String literals carry their own words; the value is the expression's.
    expr = re.sub(r'"[^"]*"', '""', expr)
    if not expr or re.fullmatch(r'[0-9.+\-*/ ()%]+', expr):
        return True
    idents = re.findall(r"[A-Za-z_]\w*", expr)
    if not idents:
        return True
    ident = idents[-1]
    parts = CAMEL.findall(ident)
    last = parts[-1].lower() if parts else ident.lower()
    if last in SAFE_PUBLIC or ident.lower() in SAFE_PUBLIC:
        return True
    return ident.lower().startswith(SAFE_PREFIX)


def check_privacy(path, added):
    swift = path.endswith(".swift") and path.startswith(MAC_SRC + MAC_TESTS)
    kotlin = path.endswith(".kt") and path.startswith(WATCH_SRC + WATCH_TESTS)
    if not (swift or kotlin):
        return
    for n, text in sorted(added.items()):
        code, comment = split_code(text)
        if not LOG_CALL.search(code) or escaped(comment, "log-ok:"):
            continue
        if swift:
            exprs = [m.group(0)[2:-1] for m in SWIFT_INTERP.finditer(code)]
        else:
            exprs = [m.group(1) or m.group(2) for m in KT_INTERP.finditer(code)]
        for expr in exprs:
            if (swift and PRIVATE_ARG.search(expr)) or (not swift and KT_PRIVACY.search(expr)):
                continue
            names = sensitive_names(expr)
            if names:
                add(path, n, "R-PRIV-1",
                    "log interpolates %s: log an id, count or state, or mark it "
                    "privacy: .private (or // log-ok: <reason>)" % names[0])
            elif not public_value(expr):
                add(path, n, "R-PRIV-1",
                    "public log value %s: mark it privacy: .private, or log an "
                    "id, count, size, state or package name (or // log-ok: <reason>)"
                    % expr.strip())


SUPPRESSION = re.compile(r"swiftlint:disable|@Suppress\(|@SuppressWarnings\b|#warning\b|"
                         r"swift-format-ignore|\bXCTSkip\b|@Ignore\b|@Disabled\b")


def check_suppressions(path, added):
    if not (path.startswith(CODE_ROOTS) and
            path.endswith((".swift", ".kt", ".kts", ".java"))):
        return
    for n, text in sorted(added.items()):
        if SUPPRESSION.search(text):
            add(path, n, "R-SUPP-1",
                "suppression or skipped test: needs the reviewer's sign-off (AGENTS.md)")


# --- R-KEY-2: no key material in logs ---------------------------------------

HEX64 = re.compile(r"\b[0-9a-fA-F]{64}\b")
SECRET_NAMES = {"secret", "sessionkey", "privatekey", "privkey", "priv", "nonce", "nonces",
                "pin", "password", "passcode", "sharedsecret", "seed", "hmac", "z"}


def check_key_material(path, added):
    """A log may name a key's state and an 8-hex hash prefix, never key
    material: private keys, the session key, shared secrets, nonces, MACs, the
    typed PIN or a password (AGENTS.md "Never trade away")."""
    if not path.endswith((".swift", ".kt", ".java")):
        return
    for n, text in sorted(added.items()):
        code, comment = split_code(text)
        if not LOG_CALL.search(code) or escaped(comment, "log-ok:"):
            continue
        if HEX64.search(code):
            add(path, n, "R-KEY-2",
                "log carries 64 hex characters (key material); log an 8-hex prefix or a state")
            continue
        if path.endswith(".swift"):
            exprs = [m.group(0)[2:-1] for m in SWIFT_INTERP.finditer(code)]
        else:
            exprs = [m.group(1) or m.group(2) for m in KT_INTERP.finditer(code)]
        for expr in exprs:
            idents = [i.lower() for i in re.findall(r"[A-Za-z_]\w*", SWIFT_PRIVACY.sub("", expr))]
            hit = next((i for i in idents if i in SECRET_NAMES), None)
            # secret.count or peer.size is a size, not the secret.
            if hit and idents[-1] not in SAFE_PUBLIC:
                add(path, n, "R-KEY-2",
                    "log interpolates %s (key material or a secret): log its size or state" % hit)
                break


# --- R-KEY-3: the app never reads the session key's secret ------------------

APP_SRC = ("macos/Sources/",)
SESSION_KEY_READ = re.compile(r"\bWatchSessionKey\.load\s*\(")


def check_app_key_read(path, added):
    """The keys stay with the agent. The app asks only whether a pairing is
    stored (`WatchSessionKey.isStored()`); reading the data from the app shows a
    keychain prompt, and after a rebuild one on every refresh (2026-12-02)."""
    if not (path.startswith(APP_SRC) and path.endswith(".swift")):
        return
    for n, text in sorted(added.items()):
        code, _ = split_code(text)
        if SESSION_KEY_READ.search(code):
            add(path, n, "R-KEY-3",
                "the app reads the session key; use WatchSessionKey.isStored() "
                "(only the agent reads the keys)")


# --- R-AGENT-1: the agent never runs an AppKit app ---------------------------

AGENT_SRC = ("smartcard-poc/Agent/AgentSources/",)
AGENT_APPKIT_APP = re.compile(r"\bNSApplication\.shared\b|\bNSApp\b|\bsetActivationPolicy\b|"
                              r"\bNSApplicationDelegate\b|\bNSApplicationMain\b")


def check_agent_app(path, added):
    """The agent (MAC-21, `WatchUnlock --agent`) runs a plain run loop. As an
    NSApplication it counts as an app in the background: bluetoothd then gives
    its scans no advertisements and it never finds the watch, at the lock
    screen or for Link to Login (2026-12-02, MAC-23)."""
    if not (path.startswith(AGENT_SRC) and path.endswith(".swift")):
        return
    for n, text in sorted(added.items()):
        code, _ = split_code(text)
        if AGENT_APPKIT_APP.search(code):
            add(path, n, "R-AGENT-1",
                "the agent runs as an AppKit app; bluetoothd then treats it as a "
                "background app and its scans find no watch (MAC-23)")


# --- R-AUTH-1: lock screen only ----------------------------------------------

AUTH_WRITE = re.compile(r"authorizationdb\s+write|/etc/pam\.d|/Library/Security/SecurityAgentPlugins|"
                        r"enforceSmartCard|checkCertificateTrust|com\.apple\.security\.smartcard")


def check_auth(path, added):
    """Code and scripts never change how macOS authenticates beyond our own
    sc_auth pairing (AGENTS.md "Lock screen only"). A read-only use carries
    `auth-read: <reason>` in a comment on the same line."""
    if not (path.startswith(CODE_ROOTS) and path.endswith((".swift", ".kt", ".sh", ".py", ".plist"))):
        return
    if path.startswith("scripts/") and "check-rules" in path:
        return  # the rule's own patterns and tests
    for n, text in sorted(added.items()):
        code, comment = split_code(text) if path.endswith((".swift", ".kt")) else (text, text)
        if AUTH_WRITE.search(code) and "auth-read:" not in comment:
            add(path, n, "R-AUTH-1",
                "touches the system's login or authorization config; lock screen only "
                "(AGENTS.md), or mark a read-only use `auth-read: <reason>`")


# --- R-CHECK-1: weakened checks (REVIEW) -------------------------------------

NUMBER = re.compile(r"\d+(?:\.\d+)?")


def check_weakened(path, info, lines, base, base_text_for):
    if path == "docs/NFR.md":
        for hunk in info["hunks"]:
            before = sorted(NUMBER.findall(" ".join(t for _, t in hunk["removed"])))
            after = sorted(NUMBER.findall(" ".join(t for _, t in hunk["added"])))
            if before and after and before != after and hunk["added"]:
                add(path, hunk["added"][0][0], "R-CHECK-1",
                    "NFR text changed: %s -> %s; limits need the reviewer's sign-off"
                    % (" ".join(before), " ".join(after)))


# --- report ------------------------------------------------------------------

def report(args, file_count):
    fails = [f for f in FINDINGS if f[2] not in REVIEW_RULES]
    reviews = [f for f in FINDINGS if f[2] in REVIEW_RULES]
    if args.all:
        for path, line, rule, message in sorted(FINDINGS):
            tag = " REVIEW" if rule in REVIEW_RULES else ""
            print("%s:%d: %s%s %s" % (path, line, rule, tag, message))
        print("legacy counts (--all: every line as it is, nothing fails here):")
        for rule in RULE_ORDER:
            print("  %-11s %d" % (rule, sum(1 for f in FINDINGS if f[2] == rule)))
        print("check-rules --all: %d findings in %d files" % (len(FINDINGS), file_count))
        return 0
    for path, line, rule, message in sorted(FINDINGS):
        tag = " REVIEW" if rule in REVIEW_RULES else ""
        print("%s:%d: %s%s %s" % (path, line, rule, tag, message))
    tail = ""
    if reviews:
        tail = "; %d REVIEW line%s need%s the reviewer's sign-off" % (
            len(reviews), "" if len(reviews) == 1 else "s", "s" if len(reviews) == 1 else "")
    if fails:
        print("check-rules: FAIL (base %s): %d failure%s%s" % (
            args.base, len(fails), "" if len(fails) == 1 else "s", tail))
        return 1
    print("check-rules: PASS (base %s, %d files checked)%s" % (args.base, file_count, tail))
    return 0


def main():
    parser = argparse.ArgumentParser(prog="check-rules.sh")
    parser.add_argument("--base", default="main", help="ref to compare against (default main)")
    parser.add_argument("--all", action="store_true",
                        help="count every line, legacy included; never fails")
    args = parser.parse_args()
    if not args.all:
        rc, _ = git("rev-parse", "--verify", "--quiet", args.base + "^{commit}")
        if rc:
            die("base '%s' not found; pass --base REF" % args.base)
    base = None if args.all else args.base
    files = all_files() if args.all else changed_files(args.base)
    for path in sorted(files):
        info = files[path]
        if not info["added"] and not info["removed"]:
            continue
        lines = lines_of(read_text(path))
        added = info["added"]
        check_swift_source(path, added)
        check_swift_tests(path, added)
        check_kotlin_tests(path, added, lines)
        check_privacy(path, added)
        check_key_material(path, added)
        check_app_key_read(path, added)
        check_agent_app(path, added)
        check_suppressions(path, added)
        check_auth(path, added)
        check_weakened(path, info, lines, base,
                       lambda p=path: git_show(base, p) if base else None)
    return report(args, len(files))


if __name__ == "__main__":
    sys.exit(main())
PY
