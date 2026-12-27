"""Checks the formatting of texts as a server for Wired 1.2 does, and makes the text for older clients.

  styles.py FILE    checks the examples of a file such as tests/fixtures/styles.json, and prints those that are wrong
"""

import json
import re
import sys

COLORS = [prefix + name for prefix in ("", "bright-") for name in "black red green yellow blue magenta cyan white".split()]
DEPTHS = ("1", "2", "3", "4")
ARGUMENTS = {"color": COLORS, "item": (None,) + DEPTHS, "number": (None,) + DEPTHS}
KINDS = ("bold", "italic", "strike", "code", "color", "link", "quote", "item", "number", "pre")
BLOCKS = ("quote", "item", "number", "pre")
RANGE = re.compile(r"([a-z]+):([0-9]{1,7}),([0-9]{1,7})(?::([!-~]+))?")
ADDRESS = re.compile(r"(?:https?|wired)://(?:[A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{0,5})?"
                     r"(?:[/?#](?:[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=-]|%[0-9A-Fa-f]{2})*)?")
MAXIMUM_LENGTH = 16384
MAXIMUM_ADDRESS_LENGTH = 2048


def parse(style):
    """The ranges with their kind, start, end and argument, or None if the format is wrong."""
    ranges = []
    for part in style.split(" ") if style else []:
        match = RANGE.fullmatch(part)
        if not match or match[1] not in KINDS:
            return None
        kind, argument = match[1], match[4]
        if kind == "link":
            if not argument or len(argument) > MAXIMUM_ADDRESS_LENGTH or not ADDRESS.fullmatch(argument):
                return None
        elif argument not in ARGUMENTS.get(kind, (None,)):
            return None
        ranges.append((kind, int(match[2]), int(match[2]) + int(match[3]), argument))
    return ranges


def can_overlap(first, second):
    kinds = {"item" if kind == "number" else kind for kind in (first[0], second[0])}
    if len(kinds) == 1 or "pre" in kinds:
        return False
    if kinds == {"quote", "item"}:
        return first[1] <= second[1] and second[2] <= first[2] or second[1] <= first[1] and first[2] <= second[2]
    return "code" not in kinds or bool(kinds & {"link", "quote", "item"})


def is_valid(text, style, maximum_count=256, maximum_text=65536):
    """Whether a server accepts the text, which is bytes, with the formatting."""
    ranges = parse(style)
    if ranges is None or len(ranges) > maximum_count or len(style) > MAXIMUM_LENGTH:
        return False
    if [each[1] for each in ranges] != sorted(each[1] for each in ranges):
        return False
    for kind, start, end, _ in ranges:
        if start == end or end > len(text) or any(place < len(text) and text[place] & 0xC0 == 0x80 for place in (start, end)):
            return False
        if kind in BLOCKS and not ((start == 0 or text[start - 1:start] == b"\n") and text[end:end + 1] in (b"", b"\n")):
            return False
        if kind in ("code", "link") and b"\n" in text[start:end]:
            return False
    for index, first in enumerate(ranges):
        for second in ranges[index + 1:]:
            if second[1] >= first[2]:
                break
            if not can_overlap(first, second):
                return False
    return len(fallback(text, style)) <= maximum_text


def fallback(text, style):
    """The text for those who can't see the formatting."""
    ranges = parse(style)
    insertions = [(end, b" (" + argument.encode() + b")") for kind, start, end, argument in ranges
                  if kind == "link" and text[start:end] != argument.encode()]
    start = 0
    for line in text.split(b"\n"):
        end = start + len(line)
        if any(kind == "quote" and first <= start and end <= last for kind, first, last, _ in ranges):
            insertions.append((start, b"> "))
        if any(kind in ("item", "number") and first == start for kind, first, _, _ in ranges):
            insertions.append((start, b"- "))
        start = end + 1
    result, position = b"", 0
    for place, insertion in sorted(insertions, key=lambda insertion: insertion[0]):
        result += text[position:place] + insertion
        position = place
    return result + text[position:]


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as file:
        examples = json.load(file)["examples"]
    wrong = [example["name"] for example in examples if is_valid(example["text"].encode(), example["style"]) != example["accepted"]
             or example["accepted"] and fallback(example["text"].encode(), example["style"]).decode() != example["fallback"]]
    for name in wrong:
        print(name)
    sys.exit(1 if wrong or not examples else 0)
