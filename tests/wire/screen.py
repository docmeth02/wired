"""A small terminal emulator: what a user would see after the output of a program."""

import re
import unicodedata

SEQUENCE = re.compile(r"\x1b\[([?>]?)([0-9;]*)([@-~])|\x1b[()][0-9A-Za-z]|\x1b[=>78MDEHc]")
INCOMPLETE = re.compile(r"\x1b(\[[?>]?[0-9;]*|[()])?$")
IGNORED = "mhlnt"


def width(character):
    if unicodedata.combining(character) or unicodedata.category(character) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(character) in "WF" else 1


class Screen:
    """Supports what wire and readline use. Anything else is collected in `unexpected`."""

    def __init__(self, rows, columns):
        self.unexpected = []
        self.pending = ""
        self.row = self.column = 0
        self.resize(rows, columns)

    def resize(self, rows, columns):
        self.rows, self.columns = rows, columns
        self.top, self.bottom = 0, rows - 1
        self.cells = [self._blank() for _ in range(rows)]
        self.row, self.column = min(self.row, rows - 1), min(self.column, columns - 1)

    def _blank(self):
        return [" "] * self.columns

    def lines(self):
        return ["".join(row).rstrip() for row in self.cells]

    def text(self):
        return "\n".join(self.lines())

    def feed(self, text):
        text, self.pending = self.pending + text, ""
        position = 0
        while position < len(text):
            character = text[position]
            if character == "\x1b":
                match = SEQUENCE.match(text, position)
                if match:
                    self._sequence(match)
                    position = match.end()
                    continue
                if INCOMPLETE.match(text, position):
                    self.pending = text[position:]
                    return
                self.unexpected.append(text[position:position + 10])
            elif character == "\n":
                self._line_feed()
            elif character == "\r":
                self.column = 0
            elif character == "\b":
                self.column = max(0, min(self.column, self.columns - 1) - 1)
            elif character == "\a":
                pass
            elif unicodedata.category(character) == "Cc":
                self.unexpected.append(character)
            else:
                self._put(character)
            position += 1

    def _line_feed(self):
        if self.row == self.bottom:
            del self.cells[self.top]
            self.cells.insert(self.bottom, self._blank())
        elif self.row < self.rows - 1:
            self.row += 1

    def _put(self, character):
        size = width(character)
        if size == 0:
            if self.column > 0:
                self.cells[self.row][self.column - 1] += character
            return
        if size > self.columns:
            return
        if self.column + size > self.columns:
            self.column = 0
            self._line_feed()
        self.cells[self.row][self.column] = character
        if size == 2:
            self.cells[self.row][self.column + 1] = ""
        self.column += size

    def _sequence(self, match):
        private, parameters, final = match.groups()
        if final is None:
            return
        numbers = [int(number or 0) for number in parameters.split(";")]
        first = numbers[0]
        row = self.cells[self.row]
        column = min(self.column, self.columns - 1)
        if final == "H":
            self.row = min(max(first, 1), self.rows) - 1
            self.column = min(max((numbers + [1])[1], 1), self.columns) - 1
        elif final == "r":
            top, bottom = max(first, 1) - 1, min((numbers + [self.rows])[1] or self.rows, self.rows) - 1
            if top < bottom:
                self.top, self.bottom = top, bottom
            self.row = self.column = 0
        elif final == "J":
            if first == 0:
                row[column:] = [" "] * (self.columns - column)
            for index in range(self.row + 1 if first == 0 else 0, self.rows):
                self.cells[index] = self._blank()
        elif final == "K":
            row[column:] = [" "] * (self.columns - column)
        elif final == "P":
            del row[column:column + max(first, 1)]
            row += [" "] * (self.columns - len(row))
        elif final == "@":
            row[column:column] = [" "] * max(first, 1)
            del row[self.columns:]
        elif final == "A":
            self.row = max(self.row - max(first, 1), 0)
        elif final == "B":
            self.row = min(self.row + max(first, 1), self.rows - 1)
        elif final == "C":
            self.column = min(self.column + max(first, 1), self.columns - 1)
        elif final == "D":
            self.column = max(column - max(first, 1), 0)
        elif final == "G":
            self.column = min(max(first, 1), self.columns) - 1
        elif final not in IGNORED:
            self.unexpected.append(match.group())
