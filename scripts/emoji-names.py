#!/usr/bin/env python3
"""Makes the table with the names of emoji for the Mac client from a version of gemoji, which has those of GitHub:

	scripts/emoji-names.py > WiredMac/Model/EmojiTable.swift

The licence of gemoji is in WiredMac/gemoji-LICENSE.txt."""

import hashlib
import json
import urllib.request

VERSION = "v4.1.0"
CHECKSUM = "b174ae2aeb321b52f64adb9ff412f966a7f338839d780784dd15dcad702c2dd6"
# What macOS 14.0 can show.
NEWEST_UNICODE = (15, 0)

url = f"https://raw.githubusercontent.com/github/gemoji/{VERSION}/db/emoji.json"

with urllib.request.urlopen(url) as answer:
	data = answer.read()

if hashlib.sha256(data).hexdigest() != CHECKSUM:
	raise SystemExit(f"{url} is not what it was")

print(f"""// Made by scripts/emoji-names.py from gemoji {VERSION}, Copyright (c) 2019 GitHub, Inc., MIT License.

enum EmojiTable {{
	/// An emoji and its names in each line.
	static let text = \"\"\"""")

for emoji in json.loads(data):
	version = tuple(int(part) for part in emoji["unicode_version"].split(".")) if emoji["unicode_version"] else (0,)

	if version <= NEWEST_UNICODE:
		print("\t\t" + " ".join([emoji["emoji"], *emoji["aliases"]]))

print('\t\t"""\n}')
