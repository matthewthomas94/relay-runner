#!/usr/bin/env python3
"""Generate the icon data drawn by LucideImage, from Rune Icons.

Downloads public/normal/<category>/<name>.svg for every entry in ICONS from the
Rune Icons repository at RUNE_COMMIT, parses each file's elements and writes
Sources/relay-runner/Board/LucideIcons.generated.swift. The renderer that turns
that data into SwiftUI images is Sources/relay-runner/Board/LucideIcon.swift.
The Swift types keep their Lucide names from when the app drew Lucide icons.

Usage:
    /opt/homebrew/bin/python3 -I scripts/generate-lucide-icons.py [--cache DIR]

With --cache, each SVG is read from DIR/<commit>/<category>/<name>.svg when
that file exists and is saved there after a download, so a re-run needs no
network. Without it, every SVG is downloaded. An unknown element or attribute,
a missing icon, or a root <svg> that differs from Rune's standard header stops
the script before anything is written.

To move to a newer Rune Icons commit, change RUNE_COMMIT, re-run, and review
the diff of the generated file. Rune's icons are Apache 2.0 licensed; see
THIRD_PARTY_NOTICES.md.
"""

from __future__ import annotations

import argparse
import re
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

# The Rune Icons commit every SVG is read from, recorded for audit. Rune
# publishes no release tags, so the commit is the pin.
RUNE_COMMIT = "0da26cdcd73929f4d0749050d38f11f6b8c682ca"
RAW_URL = "https://raw.githubusercontent.com/Runeicons/runeicons/{commit}/public/normal/{path}.svg"

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "Sources/relay-runner/Board/LucideIcons.generated.swift"

# The app's icon names, alphabetical, each with the Rune outline icon it draws
# as <category>/<name> under public/normal. A name becomes a camelCase
# LucideIcon case and its raw value, which the app stores for a project's icon,
# so the names stay as they were when the app drew Lucide icons. Where Rune has
# no icon of that name, the entry names the closest Rune icon instead.
ICONS = {
    "arrow-down": "arrows/arrow-down",
    "arrow-down-to-line": "arrows/arrow-down-to-line",
    "arrow-right": "arrows/arrow-right",
    "arrow-up": "arrows/arrow-up",
    "arrow-up-right": "arrows/arrow-up-right",
    "badge-check": "indicators/circle-check",
    "check": "indicators/check",
    "chevron-down": "arrows/chevron-down",
    "chevron-left": "arrows/chevron-left",
    "chevron-right": "arrows/chevron-right",
    "circle": "indicators/circle-dot",
    "circle-check": "indicators/circle-check",
    "circle-exclamation-point": "indicators/circle-alert",
    "circle-minus": "indicators/circle-x",
    "circle-question-mark": "indicators/circle-question-mark",
    "circle-user": "indicators/circle-user",
    "circle-x": "indicators/circle-x",
    "clock": "schedule/clock",
    "columns-3": "layouts/columns-3",
    "copy": "code/copy",
    "download": "arrows/arrow-down-to-line",
    "ellipsis": "layouts/grip-horizontal",
    "external-link": "indicators/square-arrow-out-up-right",
    "fast-forward": "arrows/skip-forward",
    "file": "documents/file",
    "file-text": "documents/file-text",
    "folder": "documents/folder",
    "folder-open": "documents/folder-open",
    "folder-plus": "documents/folder-plus",
    "forward": "arrows/arrow-right",
    "git-branch": "code/git-branch",
    "grip-vertical": "layouts/grip-vertical",
    "hand": "senses/hand",
    "hourglass": "schedule/clock",
    "house": "tools/house",
    "image": "playback/image",
    "image-plus": "playback/image-plus",
    "info": "indicators/info",
    "kanban": "layouts/kanban",
    "laptop": "gadgets/laptop",
    "laptop-minimal": "gadgets/laptop",
    "layers": "layouts/layers-2",
    "link": "code/link",
    "locate": "tools/map-pin",
    "lock": "identity/lock",
    "lock-open": "identity/lock-open",
    "log-out": "identity/log-out",
    "map-pin": "tools/map-pin",
    "maximize-2": "arrows/move",
    "message-circle": "messaging/message-circle",
    "mic": "playback/mic",
    "mic-off": "playback/mic-off",
    "minus": "indicators/minus",
    "moon": "nature/moon",
    "notebook-text": "documents/file-text",
    "octagon-x": "indicators/circle-x",
    "panel-top": "layouts/panel-top",
    "paperclip": "documents/paperclip",
    "pause": "playback/pause",
    "pencil": "tools/pencil",
    "play": "playback/play",
    "plus": "indicators/plus",
    "pointer": "senses/pointer",
    "power": "other/zap",
    "qr-code": "layouts/grid-2x2",
    "refresh-cw": "schedule/refresh-cw",
    "rotate-ccw": "arrows/rotate-ccw",
    "rotate-cw": "arrows/rotate-cw",
    "save": "documents/save",
    "search": "tools/search",
    "settings": "tools/settings",
    "shield": "identity/shield",
    "shield-check": "identity/shield-check",
    "smartphone": "gadgets/tablet",
    "sparkles": "tools/sparkles",
    "square": "indicators/square-stop",
    "square-arrow-out-up-right": "indicators/square-arrow-out-up-right",
    "square-dashed": "playback/image",
    "square-pen": "tools/pencil",
    "square-terminal": "code/terminal",
    "terminal": "code/terminal",
    "ticket": "money/tag",
    "trash": "tools/trash",
    "triangle-exclamation-point": "indicators/triangle-alert",
    "video": "playback/video",
    "volume-2": "playback/volume-2",
    "wifi": "other/wifi",
    "x": "indicators/x",
    "zap": "other/zap",
}

SVG_NS = "{http://www.w3.org/2000/svg}"

# Rune's standard root header. Any other root attribute, or a different
# value, means the source format changed and the renderer needs a look.
ROOT_ATTRIBUTES = {
    "width": "24",
    "height": "24",
    "viewBox": "0 0 24 24",
    "fill": "none",
}

# Supported child elements: required attributes, then optional attributes with
# their SVG defaults (None means "absent", resolved by the renderer).
ELEMENTS: dict[str, tuple[list[str], dict[str, str | None]]] = {
    "path": (["d"], {}),
    "circle": (["r"], {"cx": "0", "cy": "0"}),
    "ellipse": (["rx", "ry"], {"cx": "0", "cy": "0"}),
    "rect": (["width", "height"], {"x": "0", "y": "0", "rx": None, "ry": None}),
    "line": ([], {"x1": "0", "y1": "0", "x2": "0", "y2": "0"}),
    "polyline": (["points"], {}),
    "polygon": (["points"], {}),
}

# Rune paints each element itself, in black standing for the current colour. An
# element is either stroked the standard way or, for a few small dots, filled
# and not stroked. The renderer strokes round at the app's own width.
PAINT_ATTRIBUTES = ("fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin")
STROKED = {"stroke": "black", "stroke-width": "2", "stroke-linecap": "round", "stroke-linejoin": "round"}
FILLED = {"fill": "black"}

# The only group accepted: one clipped to the whole viewBox, which design tools
# add on export as
#   <g clip-path="url(#id)">…</g>
#   <defs><clipPath id="id"><rect width="24" height="24" fill="white"/></clipPath></defs>
# The renderer draws every icon unclipped in that box, so the group's children
# are emitted as they are.
CLIP_REFERENCE = re.compile(r"url\(#([A-Za-z0-9_-]+)\)")
VIEWBOX_CLIP_RECT = {"width": "24", "height": "24", "fill": "white"}

NAME = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
RUNE_PATH = re.compile(rf"{NAME.pattern}/{NAME.pattern}")
NUMBER = re.compile(r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?")
SEPARATORS = re.compile(r"[\s,]*")
PATH_DATA = re.compile(r"\s*[Mm][MmLlHhVvCcSsQqTtAaZz0-9eE.,+\-\s]*")

# Swift keywords a case name could collide with; those are backtick-escaped.
SWIFT_KEYWORDS = {
    "as", "break", "case", "catch", "class", "continue", "default", "defer",
    "do", "else", "enum", "extension", "fallthrough", "false", "for", "func",
    "guard", "if", "import", "in", "init", "inout", "internal", "is", "let",
    "nil", "operator", "private", "protocol", "public", "repeat", "rethrows",
    "return", "self", "static", "struct", "subscript", "super", "switch",
    "throw", "throws", "true", "try", "typealias", "var", "where", "while",
}


class GenerationError(Exception):
    pass


def case_name(name: str) -> str:
    head, *rest = name.split("-")
    camel = head + "".join(part[:1].upper() + part[1:] for part in rest)
    return f"`{camel}`" if camel in SWIFT_KEYWORDS else camel


def swift_number(text: str, where: str) -> str:
    if not NUMBER.fullmatch(text.strip()):
        raise GenerationError(f"{where}: not a number: {text!r}")
    value = float(text)
    if value.is_integer():
        return str(int(value))
    return repr(value)


def number_list(text: str, where: str) -> list[str]:
    """Tokenises an SVG number list, accepting the compact forms SVG allows."""
    numbers: list[str] = []
    position = SEPARATORS.match(text, 0).end()
    while position < len(text):
        match = NUMBER.match(text, position)
        if not match:
            raise GenerationError(f"{where}: unexpected {text[position:]!r} in {text!r}")
        numbers.append(swift_number(match.group(), where))
        position = SEPARATORS.match(text, match.end()).end()
    return numbers


def load_svg(name: str, cache: Path | None) -> str | None:
    """Returns the SVG source, or None when the icon does not exist at the commit."""
    cached = cache / RUNE_COMMIT / f"{ICONS[name]}.svg" if cache else None
    if cached and cached.is_file():
        return cached.read_text(encoding="utf-8")
    url = RAW_URL.format(commit=RUNE_COMMIT, path=ICONS[name])
    try:
        with urllib.request.urlopen(url, timeout=30) as response:
            source = response.read().decode("utf-8")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise GenerationError(f"{name}: HTTP {error.code} from {url}") from error
    except urllib.error.URLError as error:
        raise GenerationError(f"{name}: could not download {url}: {error.reason}") from error
    if cached:
        cached.parent.mkdir(parents=True, exist_ok=True)
        cached.write_text(source, encoding="utf-8")
    return source


def local_tag(element: ET.Element, where: str) -> str:
    if not element.tag.startswith(SVG_NS):
        raise GenerationError(f"{where}: element outside the SVG namespace: {element.tag}")
    return element.tag[len(SVG_NS):]


def element_literal(element: ET.Element, where: str) -> str:
    tag = local_tag(element, where)
    if tag not in ELEMENTS:
        raise GenerationError(f"{where}: unsupported element <{tag}>")
    if len(element) or (element.text or "").strip():
        raise GenerationError(f"{where}: <{tag}> has unexpected content")
    where = f"{where} <{tag}>"
    attributes = dict(element.attrib)
    paint = {key: attributes.pop(key) for key in PAINT_ATTRIBUTES if key in attributes}
    literal = shape_literal(tag, attributes, where)
    if paint == STROKED:
        return literal
    if paint == FILLED:
        return f".filled({literal})"
    raise GenerationError(f"{where}: unsupported paint {paint}")


def viewbox_clip_ids(defs: ET.Element, where: str) -> set[str]:
    """The ids of a <defs>'s clip paths, each of which must be the whole viewBox."""
    ids: set[str] = set()
    for clip in defs:
        rects = list(clip)
        if (local_tag(clip, where) != "clipPath" or set(clip.attrib) != {"id"} or len(rects) != 1
                or local_tag(rects[0], where) != "rect" or rects[0].attrib != VIEWBOX_CLIP_RECT
                or len(rects[0])):
            raise GenerationError(f"{where}: <defs> holds something other than a whole-viewBox clip path")
        ids.add(clip.attrib["id"])
    if defs.attrib or not ids:
        raise GenerationError(f"{where}: unsupported <defs>")
    return ids


def shape_literal(tag: str, attributes: dict[str, str], where: str) -> str:
    required, optional = ELEMENTS[tag]
    unknown = set(attributes) - set(required) - set(optional)
    if unknown:
        raise GenerationError(f"{where}: unsupported attribute(s) {sorted(unknown)}")
    missing = [key for key in required if key not in attributes]
    if missing:
        raise GenerationError(f"{where}: missing attribute(s) {missing}")
    values = {**optional, **attributes}

    def number(key: str) -> str:
        return swift_number(values[key], f"{where} {key}")

    if tag == "path":
        data = values["d"]
        if not PATH_DATA.fullmatch(data):
            raise GenerationError(f"{where}: unexpected path data {data!r}")
        return f'.path("{" ".join(data.split())}")'
    if tag == "circle":
        return f".circle(cx: {number('cx')}, cy: {number('cy')}, r: {number('r')})"
    if tag == "ellipse":
        return (f".ellipse(cx: {number('cx')}, cy: {number('cy')}, "
                f"rx: {number('rx')}, ry: {number('ry')})")
    if tag == "rect":
        corners = "".join(f", {key}: {number(key)}" for key in ("rx", "ry") if values[key] is not None)
        return (f".rect(x: {number('x')}, y: {number('y')}, "
                f"width: {number('width')}, height: {number('height')}{corners})")
    if tag == "line":
        return (f".line(x1: {number('x1')}, y1: {number('y1')}, "
                f"x2: {number('x2')}, y2: {number('y2')})")
    points = number_list(values["points"], f"{where} points")
    if len(points) < 4 or len(points) % 2:
        raise GenerationError(f"{where}: points needs at least two x,y pairs: {values['points']!r}")
    return f".{tag}([{', '.join(points)}])"


def icon_elements(name: str, source: str) -> list[str]:
    if "<!DOCTYPE" in source or "<!ENTITY" in source:
        raise GenerationError(f"{name}: DTDs and entities are not accepted")
    try:
        root = ET.fromstring(source)
    except ET.ParseError as error:
        raise GenerationError(f"{name}: invalid XML: {error}") from error
    if root.tag != f"{SVG_NS}svg":
        raise GenerationError(f"{name}: root element is {root.tag}, not <svg>")
    if root.attrib != ROOT_ATTRIBUTES:
        raise GenerationError(f"{name}: root attributes {root.attrib} differ from {ROOT_ATTRIBUTES}")
    literals: list[str] = []
    clips: set[str] = set()
    referenced: set[str] = set()
    for child in root:
        tag = local_tag(child, name)
        if tag == "defs":
            clips |= viewbox_clip_ids(child, name)
        elif tag == "g":
            reference = CLIP_REFERENCE.fullmatch(child.attrib.get("clip-path", ""))
            if set(child.attrib) != {"clip-path"} or not reference:
                raise GenerationError(f"{name}: unsupported <g> attributes {child.attrib}")
            referenced.add(reference.group(1))
            literals += [element_literal(grandchild, name) for grandchild in child]
        else:
            literals.append(element_literal(child, name))
    if clips != referenced:
        raise GenerationError(f"{name}: clip paths {sorted(clips)} do not match those used {sorted(referenced)}")
    if not literals:
        raise GenerationError(f"{name}: no drawable elements")
    return literals


def render(icons: dict[str, list[str]]) -> str:
    lines = [
        "// Generated by scripts/generate-lucide-icons.py. Do not edit by hand; re-run the script.",
        f"// Source: Rune Icons (commit {RUNE_COMMIT}),",
        "// https://github.com/Runeicons/runeicons, public/normal/<category>/<name>.svg.",
        "// Apache License 2.0; see THIRD_PARTY_NOTICES.md.",
        "",
        "import CoreGraphics",
        "",
        "/// Icons bundled with the app, drawn from Rune Icons. The raw value is the",
        "/// name the app knows the icon by; `elements` names the Rune icon each case",
        "/// draws. Draw one with `LucideImage`.",
        "enum LucideIcon: String, CaseIterable {",
    ]
    for name in icons:
        lines.append(f'    case {case_name(name)} = "{name}"')
    lines += [
        "",
        "    /// The icon's SVG elements, in Rune's 24×24 viewBox.",
        "    var elements: [LucideElement] {",
        "        switch self {",
    ]
    for name, literals in icons.items():
        lines.append(f"        case .{case_name(name)}: // {ICONS[name]}")
        lines.append("            return [")
        lines += [f"                {literal}," for literal in literals]
        lines.append("            ]")
    lines += ["        }", "    }", "}", ""]
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--cache", type=Path, help="read and save SVGs under DIR/<commit>/")
    args = parser.parse_args()

    try:
        bad = [name for name in ICONS if not NAME.fullmatch(name)]
        if bad:
            raise GenerationError(f"not icon names: {bad}")
        bad = [path for path in ICONS.values() if not RUNE_PATH.fullmatch(path)]
        if bad:
            raise GenerationError(f"not Rune <category>/<name> paths: {bad}")
        cases = [case_name(name) for name in ICONS]
        if len(set(cases)) != len(cases):
            raise GenerationError("two icon names map to the same Swift case")

        icons: dict[str, list[str]] = {}
        missing: list[str] = []
        for name in ICONS:
            source = load_svg(name, args.cache)
            if source is None:
                missing.append(name)
            else:
                icons[name] = icon_elements(name, source)
        if missing:
            raise GenerationError(f"not found at Rune Icons {RUNE_COMMIT}: {', '.join(missing)}")
    except GenerationError as error:
        print(f"generate-lucide-icons: {error}", file=sys.stderr)
        return 1

    OUTPUT.write_text(render(icons), encoding="utf-8")
    print(f"Wrote {len(icons)} icons from Rune Icons {RUNE_COMMIT} to {OUTPUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
