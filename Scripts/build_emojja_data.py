#!/usr/bin/env python3
"""Generate Sources/TingCore/EmojjaData.swift, the emoji and symbols list of Emojja.

Emoji: every fully-qualified emoji of Unicode emoji-test.txt (order, names, groups), each with its
five one-tone skin variants. Ting shows only what the Mac's fonts draw (`EmojjaGlyphs`), so the
list may run ahead of the oldest supported macOS.
Symbols: CLDR annotations that are not emoji, plus Mac key symbols CLDR does not annotate.
Keywords: CLDR annotations and derived annotations (English).

The versions are pinned, so a run gives the same table. After a Unicode or CLDR release, raise
UNICODE_VERSION or CLDR_VERSION and run it; the app build never downloads anything:
    python3 Scripts/build_emojja_data.py
"""
import json
import re
import subprocess
import tempfile
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

UNICODE_VERSION = "18.0.0"
CLDR_VERSION = "49.0.0"  # a tag of github.com/unicode-org/cldr-json
EMOJI_TEST = f"https://www.unicode.org/Public/{UNICODE_VERSION}/emoji/emoji-test.txt"
CLDR = f"https://raw.githubusercontent.com/unicode-org/cldr-json/{CLDR_VERSION}/cldr-json"
ANNOTATIONS = f"{CLDR}/cldr-annotations-full/annotations/en/annotations.json"
DERIVED = f"{CLDR}/cldr-annotations-derived-full/annotationsDerived/en/annotations.json"
OUT = Path(__file__).resolve().parent.parent / "Sources/TingCore/EmojjaData.swift"

TONES = ["light", "medium-light", "medium", "medium-dark", "dark"]
TONE = re.compile("[\U0001F3FB-\U0001F3FF]")
HAIR = set("\U0001F9B0\U0001F9B1\U0001F9B2\U0001F9B3")
LINE = re.compile(r"^[0-9A-F ]+; fully-qualified\s+# (\S+) E[\d.]+ (.*)")

# Mac key symbols, first in the symbols; CLDR has no keywords for most of them.
MAC_KEYS = {
    "⌘": ("command", "cmd key mac"),
    "⌥": ("option", "alt opt key mac"),
    "⌃": ("control", "ctrl key mac"),
    "⇧": ("shift", "key mac"),
    "⇪": ("caps lock", "key mac"),
    "⎋": ("escape", "esc key mac"),
    "↩": ("return", "enter key mac"),
    "⌤": ("enter", "key mac"),
    "⌫": ("delete", "backspace key mac"),
    "⌦": ("forward delete", "del key mac"),
    "⇥": ("tab", "key mac"),
    "⇤": ("back tab", "key mac"),
    "⏏": ("eject", "key mac"),
    "␣": ("space", "key mac"),
    "⇞": ("page up", "pgup key mac"),
    "⇟": ("page down", "pgdn key mac"),
    "": ("apple logo", "mac"),
    "✓": ("check mark", "tick yes done"),
    "✗": ("ballot x", "cross no"),
}
SYMBOL_GROUPS = ["Keys", "Arrows", "Math", "Currency", "Punctuation", "Shapes", "Other"]


@dataclass
class Entry:
    char: str
    name: str
    keywords: list[str]
    tones: list[str] = field(default_factory=list)

    def line(self) -> str:
        name_words = set(self.name.lower().replace(":", " ").split())
        words = []
        for keyword in self.keywords:
            k = keyword.lower()
            if k not in name_words and k != self.name.lower() and k not in words:
                words.append(k)
        fields = [self.char, self.name, " ".join(words), " ".join(self.tones)]
        for f in fields:
            assert "|" not in f and "\n" not in f and '"""#' not in f, f
        return "|".join(fields)


def fetch(url: str, folder: Path) -> Path:
    path = folder / url.rsplit("/", 1)[1]
    subprocess.run(["curl", "-fsSL", "-o", str(path), url], check=True)
    return path


def bare(s: str) -> str:
    return s.replace("️", "")


def symbol_group(c: str) -> str:
    cp = ord(c)
    category = unicodedata.category(c)
    if 0x2190 <= cp <= 0x21FF or 0x27F0 <= cp <= 0x27FF or 0x2900 <= cp <= 0x297F:
        return "Arrows"
    if category == "Sc":
        return "Currency"
    if category == "Sm" or 0x2200 <= cp <= 0x22FF or 0x2A00 <= cp <= 0x2AFF:
        return "Math"
    if 0x25A0 <= cp <= 0x25FF:
        return "Shapes"
    if category.startswith("P"):
        return "Punctuation"
    return "Other"


def main() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        test = fetch(EMOJI_TEST, folder).read_text(encoding="utf-8")
        notes = json.loads(fetch(ANNOTATIONS, folder).read_text(encoding="utf-8"))["annotations"]["annotations"]
        derived = json.loads(fetch(DERIVED, folder).read_text(encoding="utf-8"))["annotationsDerived"]["annotations"]
    version = re.search(r"^# Version: (\S+)", test, re.M)[1]

    def keywords(c: str) -> list[str]:
        note = notes.get(c) or notes.get(bare(c)) or derived.get(c) or derived.get(bare(c)) or {}
        return note.get("default", [])

    groups: dict[str, list[Entry]] = {}
    by_name: dict[str, Entry] = {}
    toned: list[tuple[str, str]] = []
    seen: set[str] = set()
    group = ""
    for line in test.splitlines():
        if line.startswith("# group: "):
            group = line[len("# group: "):]
            continue
        m = LINE.match(line)
        if not m or group == "Component":
            continue
        char, name = m[1], m[2]
        if TONE.search(char):
            toned.append((char, name))
            continue
        entry = Entry(char, name, keywords(char))
        groups.setdefault(group, []).append(entry)
        by_name[name] = entry
        seen.add(bare(char))

    # One-tone variants: "<name>: <tone> skin tone".
    variants: dict[str, dict[str, str]] = {}
    for char, name in toned:
        m = re.fullmatch(r"(.*): (light|medium-light|medium|medium-dark|dark) skin tone", name)
        if m and m[1] in by_name:
            variants.setdefault(m[1], {})[m[2]] = char
    for name, found in variants.items():
        if len(found) == len(TONES):
            by_name[name].tones = [found[t] for t in TONES]

    symbols: dict[str, list[Entry]] = {g: [] for g in SYMBOL_GROUPS}
    for c, (name, words) in MAC_KEYS.items():
        if bare(c) in seen:
            continue
        symbols["Keys"].append(Entry(c, name, words.split() + keywords(c)))
        seen.add(c)
    for c, note in notes.items():
        if bare(c) in seen or c in HAIR or TONE.search(c) or c.isascii():
            continue
        name = (note.get("tts") or [unicodedata.name(c[0], c).lower()])[0]
        symbols[symbol_group(c[0])].append(Entry(c, name, note.get("default", [])))
        seen.add(c)
    groups.update(symbols)

    lines = []
    for title, entries in groups.items():
        lines.append("|" + title)
        lines.extend(e.line() for e in entries)
    emoji = sum(len(v) for k, v in groups.items() if k not in symbols)
    header = f"""// Generated by Scripts/build_emojja_data.py; do not edit.
// Emoji {version} (emoji-test.txt), CLDR {CLDR_VERSION} English keywords and symbols. Ting hides what the fonts cannot draw.
// {emoji} emoji, {sum(len(v) for v in symbols.values())} symbols.

extension EmojjaCatalog {{
    /// "|Group" starts a group; each item is `character|name|keywords|skin-tone variants`,
    /// keywords and variants (light … dark) separated by spaces and possibly empty.
    static let data = #\"\"\"
"""
    OUT.write_text(header + "\n".join(lines) + '\n"""#\n}\n', encoding="utf-8")
    print(f"{OUT}: {emoji} emoji, {sum(len(v) for v in symbols.values())} symbols, "
          f"{sum(1 for v in by_name.values() if v.tones)} with skin tones")


if __name__ == "__main__":
    main()
