"""Command grammar: every verb, invalid input, key aliases, chord order and Command.line round trips.

The Swift CommandParser (swift/Sources/KestrelCore/Commands.swift) is the reference.
"""

import unittest

from kestrel.commands import MAX_TEXT, Chord, Command, Invalid, canonical_key, parse, quote


def ok(test, line, expected):
    test.assertEqual(parse(line), expected, line)


def bad(test, line, reason_part=""):
    r = parse(line)
    test.assertIsInstance(r, Invalid, line)
    test.assertIn(reason_part, r, line)


class VerbTests(unittest.TestCase):
    def test_move(self):
        ok(self, "move 0 0", Command("move", (0, 0)))
        ok(self, "move 1000 1000", Command("move", (1000, 1000)))

    def test_click_options(self):
        ok(self, "click 5 6 middle", Command("click", (5, 6, "middle", 1)))
        ok(self, "click 5 6 x3", Command("click", (5, 6, "left", 3)))
        ok(self, "click 5 6 right x2", Command("click", (5, 6, "right", 2)))
        ok(self, "click 5 6 x2 right", Command("click", (5, 6, "right", 2)))
        ok(self, "click 5 6 RIGHT X1", Command("click", (5, 6, "right", 1)))

    def test_double_drag_scroll(self):
        ok(self, "double 10 20", Command("click", (10, 20, "left", 2)))
        ok(self, "drag 1 2 3 4", Command("drag", (1, 2, 3, 4)))
        ok(self, "scroll 500 500 -5000 5000", Command("scroll", (500, 500, -5000, 5000)))

    def test_type_and_type_element(self):
        ok(self, 'type "hi there"', Command("type", (), "hi there"))
        ok(self, 'type ""', Command("type", (), ""))
        ok(self, 'type #0 "x"', Command("type_el", (0,), "x"))

    def test_press_focus_open_wait(self):
        ok(self, "press return", Command("press", (Chord("return"),)))
        ok(self, "press #3", Command("press_el", (3,)))
        ok(self, "focus #8", Command("focus_el", (8,)))
        ok(self, 'open "  Safari  "', Command("open", (), "Safari"))
        ok(self, "wait 0", Command("wait", (0,)))
        ok(self, "wait 10000", Command("wait", (10000,)))

    def test_chat_verbs(self):
        for v in ("say", "ask", "note", "done"):
            ok(self, f'{v} "hello"', Command(v, (), "hello"))
        ok(self, "done", Command("done", (), ""))

    def test_verb_is_case_insensitive_and_bullets_dropped(self):
        ok(self, "CLICK 1 2", Command("click", (1, 2, "left", 1)))
        for bullet in ("- ", "* ", "\u2022 "):
            ok(self, bullet + "click 1 2", Command("click", (1, 2, "left", 1)))
        ok(self, "- * click 1 2", Command("click", (1, 2, "left", 1)))

    def test_skipped_lines(self):
        for line in ("", "   ", "\t", "```", "```json", "// a comment"):
            self.assertIsNone(parse(line), repr(line))

    def test_properties(self):
        self.assertFalse(parse('say "x"').is_action)
        self.assertFalse(parse("wait 5").is_action)
        self.assertTrue(parse("move 1 1").is_action)
        self.assertTrue(parse('open "Notes"').is_action)
        self.assertEqual(parse('type #4 "x"').element_id, 4)
        self.assertEqual(parse("focus #5").element_id, 5)
        self.assertIsNone(parse("click 1 2").element_id)
        self.assertEqual(parse("click 7 8").target_point, (7, 8))
        self.assertEqual(parse("drag 1 2 3 4").target_point, (3, 4))
        self.assertIsNone(parse("move 1 2").target_point)


class InvalidTests(unittest.TestCase):
    def test_off_grid(self):
        for line in ("move -1 0", "move 0 1001", "click 1001 1", "double 0 -1", "drag 0 0 0 1001",
                     "scroll 1001 0 0 0", "scroll 0 -1 0 0"):
            bad(self, line, "0-1000 grid")

    def test_bad_counts_and_arity(self):
        bad(self, "move 1", "move needs X Y")
        bad(self, "move 1 2 3", "move needs X Y")
        bad(self, "click 1", "click needs X Y")
        bad(self, "click 1 2 x4", "unknown click option x4")
        bad(self, "click 1 2 x0", "unknown click option")
        bad(self, "click 1 2 twice", "unknown click option")
        bad(self, "double 1 2 3", "double needs")
        bad(self, "drag 1 2 3", "drag needs")
        bad(self, "scroll 1 2 3", "scroll needs")
        bad(self, "scroll 1 2 5001 0", "too large")
        bad(self, "scroll 1 2 0 -5001", "too large")
        bad(self, "wait 10001", "0-10000")
        bad(self, "wait -1", "0-10000")
        bad(self, "wait soon", "0-10000")

    def test_numbers_that_are_not_numbers(self):
        for word in ("abc", "1_0", "inf", "-inf", "nan", "1e30", "\uff15", "5\u00a0"):
            bad(self, f"move {word} 5")
        bad(self, 'move "5" 5', "move needs X Y")

    def test_rounding_matches_swift(self):
        ok(self, "move 0.5 2.5", Command("move", (1, 3)))  # halves away from zero, like Swift .rounded()
        ok(self, "move 1e2 0x10", Command("move", (100, 16)))  # Swift Double() reads both
        bad(self, "move -0.5 0", "grid")

    def test_unknown_keys_and_modifiers(self):
        bad(self, "press banana", "unknown key banana")
        bad(self, "press hyper+a", "unknown key")
        bad(self, "press cmd+", "unknown key")
        bad(self, "press +a", "unknown key")
        bad(self, "press cmd++", "unknown key")
        bad(self, "press cmd+a+b", "unknown key")
        bad(self, "press a b", "press needs one key")
        bad(self, "press", "press needs one key")

    def test_element_ids(self):
        ok(self, "press #+3", Command("press_el", (3,)))  # Swift Int("+3") == 3
        bad(self, "press #-1", "unknown key")
        bad(self, "press #\u00b2", "unknown key")
        bad(self, "press #", "unknown key")
        bad(self, "focus 3", "focus needs #N")
        bad(self, "focus #x", "focus needs #N")
        bad(self, "focus", "focus needs #N")
        bad(self, "click 1 2 x\u00b2", "unknown click option")

    def test_too_long_text(self):
        long = "a" * (MAX_TEXT + 1)
        ok(self, f'type "{"a" * MAX_TEXT}"', Command("type", (), "a" * MAX_TEXT))
        for line in (f'type "{long}"', f'type #1 "{long}"', f'say "{long}"', f'done "{long}"'):
            bad(self, line, "longer than 2000")

    def test_type_and_chat_shapes(self):
        bad(self, "type hello", 'type needs "text"')
        bad(self, 'type "a" "b"', 'type needs "text"')
        bad(self, "type #2 hello", 'type needs "text"')
        bad(self, "say hello", 'say needs "text"')
        bad(self, "ask", 'ask needs "text"')
        bad(self, 'done "a" extra', 'done needs "text"')

    def test_open_shapes(self):
        bad(self, "open Safari", 'open needs "Name"')
        bad(self, 'open "   "', "open needs a name or link")
        bad(self, 'open "' + "x" * 501 + '"', "open needs a name or link")
        ok(self, 'open " ' + "x" * 500 + ' "', Command("open", (), "x" * 500))

    def test_unknown_and_quotes(self):
        bad(self, "fly 1 2", "unknown command fly")
        bad(self, "Sure! I'll do it.", "unknown command")
        bad(self, '"click" 1 2', "must start with a command word")
        bad(self, 'type "abc', "unbalanced quotes")
        bad(self, 'type "abc\\"', "unbalanced quotes")
        bad(self, "type \u201cabc", "unbalanced quotes")

    def test_smart_quotes_and_escapes(self):
        ok(self, "type \u201chello\u201d", Command("type", (), "hello"))
        ok(self, 'type \u201chello"', Command("type", (), "hello"))
        ok(self, 'type "a\\tb\\\\c"', Command("type", (), "a\tb\\c"))
        ok(self, 'type "a\\qb"', Command("type", (), "a\\qb"))  # unknown escape kept as written
        ok(self, "say \"it's\"", Command("say", (), "it's"))
        ok(self, 'say "He said \u201chi\u201d today"', Command("say", (), "He said \u201chi\u201d today"))
        bad(self, 'type "hello\u201d', "unbalanced quotes")


class KeyTests(unittest.TestCase):
    def test_aliases(self):
        cases = {"esc": "escape", "backspace": "delete", "del": "forwarddelete", "ret": "return",
                 "comma": ",", "period": ".", "slash": "/", "minus": "-", "equal": "=", "equals": "=",
                 "semicolon": ";", "quote": "'", "backslash": "\\", "grave": "`", "leftbracket": "[",
                 "rightbracket": "]", "arrowleft": "left", "arrowright": "right", "arrowup": "up",
                 "arrowdown": "down", "page_up": "pageup", "page_down": "pagedown", "ESC": "escape", "F5": "f5"}
        for alias, key in cases.items():
            self.assertEqual(canonical_key(alias), key, alias)
        self.assertIsNone(canonical_key("f13"))

    def test_modifier_aliases(self):
        for word, mod in (("command", "cmd"), ("meta", "cmd"), ("super", "cmd"), ("opt", "option"),
                          ("alt", "option"), ("control", "ctrl"), ("fn", "fn"), ("shift", "shift")):
            self.assertEqual(Chord.parse(f"{word}+a"), Chord("a", frozenset({mod})), word)

    def test_chord_print_order(self):
        for text in ("cmd+shift+option+ctrl+fn+k", "fn+ctrl+cmd+option+shift+k", "shift+fn+cmd+ctrl+option+k"):
            self.assertEqual(str(Chord.parse(text)), "ctrl+option+shift+cmd+fn+k")
        self.assertEqual(str(Chord.parse("CMD+Shift+T")), "shift+cmd+t")
        self.assertEqual(str(Chord.parse("cmd+cmd+q")), "cmd+q")
        self.assertEqual(str(Chord.parse("Return")), "return")


class LineTests(unittest.TestCase):
    def test_round_trips(self):
        lines = [
            "move 0 1000", "click 1 2", "click 1 2 right", "click 1 2 middle x3", "click 1 2 right x2",
            "click 1 2 x3", "double 3 4", "drag 1 2 3 4", "scroll 5 6 -7 8", "press ctrl+option+shift+cmd+fn+k",
            "press #4", "focus #9", 'type #3 "x"', "wait 250", 'open "System Settings"', 'say "Paris."',
            'ask "Which one?"', 'note "id 42"', 'done "ok"', 'done ""',
        ]
        for s in lines:
            self.assertEqual(parse(s).line, s)

    def test_text_round_trips(self):
        for text in ['He said "hi"', "a\nb", "tab\there", "back\\slash", "\u201csmart\u201d", ""]:
            for verb in ("type", "say", "note"):
                cmd = Command(verb, (), text)
                self.assertEqual(parse(cmd.line), cmd, cmd.line)
            self.assertEqual(parse(Command("type_el", (2,), text).line), Command("type_el", (2,), text))

    def test_canonical_forms(self):
        self.assertEqual(parse("click 1 2 x2").line, "double 1 2")
        self.assertEqual(parse("click 1 2 left x1").line, "click 1 2")
        self.assertEqual(parse("press command+shift+t").line, "press shift+cmd+t")
        self.assertEqual(parse("press esc").line, "press escape")
        self.assertEqual(parse("done").line, 'done ""')
        self.assertEqual(quote('a"b\\c\nd\te'), '"a\\"b\\\\c\\nd\\te"')


if __name__ == "__main__":
    unittest.main()
