#!/usr/bin/env python3
"""Query an Android UIAutomator XML dump for the screenshot rig.

The journey script uses this helper instead of fragile grep/sed parsing.
It prints the centre point of a matching visible node as ``x y`` so Bash
can pass the result directly to ``adb shell input tap``.
"""

from __future__ import annotations

import argparse
import re
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass


BOUNDS_RE = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")


@dataclass(frozen=True)
class Bounds:
    left: int
    top: int
    right: int
    bottom: int

    @property
    def width(self) -> int:
        return self.right - self.left

    @property
    def height(self) -> int:
        return self.bottom - self.top

    @property
    def area(self) -> int:
        return max(0, self.width) * max(0, self.height)

    @property
    def center(self) -> tuple[int, int]:
        return ((self.left + self.right) // 2, (self.top + self.bottom) // 2)


def normalize(value: str | None) -> str:
    """Collapse layout whitespace while keeping the visible words exact."""
    if not value:
        return ""
    return " ".join(value.replace("\u00a0", " ").split())


def fold(value: str) -> str:
    """Case-fold for Material dialog labels rendered with textAllCaps."""
    return value.casefold()


def parse_bounds(node: ET.Element) -> Bounds | None:
    match = BOUNDS_RE.fullmatch(node.attrib.get("bounds", ""))
    if not match:
        return None
    bounds = Bounds(*(int(part) for part in match.groups()))
    if bounds.width <= 0 or bounds.height <= 0:
        return None
    return bounds


def is_visible(node: ET.Element) -> bool:
    # UIAutomator uses visible-to-user on current Android versions. Older
    # dumps may omit it; in that case, non-empty bounds are the best signal.
    return node.attrib.get("visible-to-user", "true").lower() != "false"


def load_nodes(path: str) -> tuple[list[ET.Element], dict[ET.Element, ET.Element]]:
    tree = ET.parse(path)
    root = tree.getroot()
    parents: dict[ET.Element, ET.Element] = {}
    nodes: list[ET.Element] = []

    def walk(node: ET.Element, parent: ET.Element | None) -> None:
        if parent is not None:
            parents[node] = parent
        if node.tag == "node":
            nodes.append(node)
        for child in list(node):
            walk(child, node)

    walk(root, None)
    return nodes, parents


def root_area(nodes: list[ET.Element]) -> int:
    areas = [bounds.area for node in nodes if (bounds := parse_bounds(node))]
    return max(areas, default=0)


def tap_bounds(
    node: ET.Element,
    parents: dict[ET.Element, ET.Element],
    screen_area: int,
) -> Bounds | None:
    """Use a clickable parent when a label itself is not the touch target.

    Bottom-navigation labels and spinner text are common examples. The
    parent is rejected if it covers most of the screen, because tapping its
    centre could hit an unrelated control; the label centre is safer then.
    """
    own = parse_bounds(node)
    if own is None:
        return None
    if node.attrib.get("clickable", "false").lower() == "true":
        return own

    current = parents.get(node)
    for _ in range(3):
        if current is None:
            break
        if current.attrib.get("clickable", "false").lower() == "true":
            parent_bounds = parse_bounds(current)
            if parent_bounds and (
                screen_area == 0 or parent_bounds.area <= screen_area * 0.60
            ):
                return parent_bounds
            break
        current = parents.get(current)
    return own


def match_rank(node: ET.Element, by: str, value: str) -> int | None:
    """Return 0 for an exact-case match, 1 for case-insensitive, else None.

    Android Material/AppCompat dialogs can expose button text in uppercase
    (for example, source label ``Discard`` appears as ``DISCARD`` in the
    UIAutomator dump). Text and content-description selectors therefore
    match case-insensitively, but exact-case candidates always rank first.
    Resource IDs remain exact because they are programmatic identifiers.
    """
    wanted = normalize(value)
    if by in ("text", "text-contains"):
        actual = normalize(node.attrib.get("text"))
    elif by in ("desc", "desc-contains"):
        actual = normalize(node.attrib.get("content-desc"))
    elif by == "id":
        resource_id = node.attrib.get("resource-id", "")
        return 0 if resource_id == value or resource_id.endswith(f":id/{value}") else None
    else:
        raise ValueError(f"unknown selector type: {by}")

    if by in ("text", "desc"):
        if actual == wanted:
            return 0
        if fold(actual) == fold(wanted):
            return 1
        return None

    if wanted in actual:
        return 0
    if fold(wanted) in fold(actual):
        return 1
    return None


def matches(node: ET.Element, by: str, value: str) -> bool:
    return match_rank(node, by, value) is not None


def find_nodes(
    nodes: list[ET.Element], by: str, value: str
) -> list[ET.Element]:
    ranked: list[tuple[int, int, ET.Element]] = []
    for index, node in enumerate(nodes):
        if not is_visible(node) or parse_bounds(node) is None:
            continue
        rank = match_rank(node, by, value)
        if rank is not None:
            ranked.append((rank, index, node))
    ranked.sort(key=lambda item: (item[0], item[1]))
    return [node for _, _, node in ranked]


def field_after_label(
    nodes: list[ET.Element], label: str
) -> ET.Element | None:
    labels = find_nodes(nodes, "text", label)
    if not labels:
        return None
    # Preserve exact-case preference for labels too: if an exact label and a
    # differently-cased label both exist, only the exact one is considered.
    exact_labels = [
        node for node in labels if normalize(node.attrib.get("text")) == normalize(label)
    ]
    if exact_labels:
        labels = exact_labels

    fields = [
        node
        for node in nodes
        if is_visible(node)
        and parse_bounds(node) is not None
        and "EditText" in node.attrib.get("class", "")
    ]
    if not fields:
        return None

    # Programmatic NEXORA screens put a label immediately above its field.
    # Score by vertical distance first, then horizontal centre distance so
    # side-by-side Android/iOS quantity fields resolve to the right column.
    best: tuple[int, int, ET.Element] | None = None
    for label_node in labels:
        label_bounds = parse_bounds(label_node)
        assert label_bounds is not None
        label_center_x = label_bounds.center[0]
        for field in fields:
            field_bounds = parse_bounds(field)
            assert field_bounds is not None
            if field_bounds.top < label_bounds.top:
                continue
            vertical = max(0, field_bounds.top - label_bounds.bottom)
            horizontal = abs(field_bounds.center[0] - label_center_x)
            candidate = (vertical, horizontal, field)
            if best is None or candidate[:2] < best[:2]:
                best = candidate
    return best[2] if best else None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xml", required=True, help="UIAutomator XML dump")
    parser.add_argument(
        "--by",
        choices=("text", "text-contains", "desc", "desc-contains", "id"),
        help="Selector type",
    )
    parser.add_argument("--value", help="Selector value")
    parser.add_argument(
        "--field-after-label",
        help="Find the EditText below this visible label (exact case preferred)",
    )
    parser.add_argument(
        "--index",
        type=int,
        default=0,
        help="Zero-based match index after exact-case preference, then document order",
    )
    parser.add_argument(
        "--print-text",
        action="store_true",
        help="Print the matched node's text instead of its centre point",
    )
    parser.add_argument(
        "--print-enabled",
        action="store_true",
        help="Print the matched node's enabled state instead of its centre point",
    )
    parser.add_argument(
        "--print-attr",
        help="Print this XML attribute from the matched node instead of its centre point",
    )
    args = parser.parse_args()

    try:
        nodes, parents = load_nodes(args.xml)
    except (OSError, ET.ParseError) as exc:
        print(f"ui_query: cannot read {args.xml}: {exc}", file=sys.stderr)
        return 2

    if args.field_after_label:
        node = field_after_label(nodes, args.field_after_label)
        selected = [node] if node is not None else []
    else:
        if not args.by or args.value is None:
            parser.error("either --field-after-label or --by/--value is required")
        selected = find_nodes(nodes, args.by, args.value)

    if args.index < 0 or args.index >= len(selected):
        return 1

    node = selected[args.index]
    if args.print_text:
        print(normalize(node.attrib.get("text")))
        return 0
    if args.print_enabled:
        print(node.attrib.get("enabled", "true").lower())
        return 0
    if args.print_attr:
        print(node.attrib.get(args.print_attr, ""))
        return 0

    bounds = tap_bounds(node, parents, root_area(nodes))
    if bounds is None:
        return 1
    x, y = bounds.center
    print(f"{x} {y}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
