#!/usr/bin/env python3
"""Unit tests for the SPDX license expression grammar: tokens, identifiers, parse trees, errors and evaluation."""
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import check_licenses  # noqa: E402


def atom(identifier, exception=None):
    return ("atom", identifier, exception)


def error_of(expression):
    """The message of the error the parser raises for an expression, or None when it parses."""
    try:
        check_licenses.parse_expression(expression)
    except check_licenses.ExpressionError as error:
        return str(error)
    return None


def evaluated(expression):
    """(allowed, rejected atoms) of an expression under the project's policy."""
    return check_licenses.evaluate(check_licenses.parse_expression(expression))


class TokenTests(unittest.TestCase):
    def test_the_legacy_slash_is_an_or_wherever_it_stands(self):
        for expression, tokens in (
            ("MIT/Apache-2.0", ["MIT", "OR", "Apache-2.0"]),
            ("MIT / Apache-2.0", ["MIT", "OR", "Apache-2.0"]),
            ("(MIT/Apache-2.0)", ["(", "MIT", "OR", "Apache-2.0", ")"]),
            ("MIT/", ["MIT", "OR"]),
            ("/MIT", ["OR", "MIT"]),
            ("MIT//Zlib", ["MIT", "OR", "OR", "Zlib"]),
            ("GPL-2.0+ WITH a/b", ["GPL-2.0+", "WITH", "a", "OR", "b"]),
        ):
            with self.subTest(expression=expression):
                self.assertEqual(check_licenses.tokens_of(expression), tokens)

    def test_blanks_separate_tokens_and_each_parenthesis_is_one(self):
        self.assertEqual(check_licenses.tokens_of("  mit   or (apache-2.0) "), ["mit", "or", "(", "apache-2.0", ")"])
        self.assertEqual(check_licenses.tokens_of("((MIT))"), ["(", "(", "MIT", ")", ")"])
        self.assertEqual(check_licenses.tokens_of(""), [])


class IdentifierTests(unittest.TestCase):
    def test_deprecated_spellings_and_the_plus_suffix_become_current_ids(self):
        for token, identifier in (
            ("GPL-2.0+", "GPL-2.0-or-later"),
            ("gpl-2.0+", "gpl-2.0-or-later"),
            ("LGPL-2.1+", "LGPL-2.1-or-later"),
            ("GPL-2.0-or-later+", "GPL-2.0-or-later"),
            ("GPL-2.0-OR-LATER+", "GPL-2.0-OR-LATER"),
            ("gpl-2.0", "GPL-2.0-only"),
            ("GPL-3.0", "GPL-3.0-only"),
            ("lgpl-2.1", "LGPL-2.1-only"),
            ("LGPL-3.0", "LGPL-3.0-only"),
            ("AGPL-3.0", "AGPL-3.0-only"),
            ("GPL-2.0-only", "GPL-2.0-only"),
            (" MIT ", "MIT"),
            ("mit", "mit"),
        ):
            with self.subTest(token=token):
                self.assertEqual(check_licenses.normalise_id(token), identifier)


class ParseTests(unittest.TestCase):
    def test_and_binds_tighter_than_or_and_parentheses_group(self):
        mit, apache, zlib = atom("MIT"), atom("Apache-2.0"), atom("Zlib")
        for expression, tree in (
            ("MIT", mit),
            ("MIT OR Apache-2.0 OR Zlib", ("or", [mit, apache, zlib])),
            ("MIT AND Apache-2.0 AND Zlib", ("and", [mit, apache, zlib])),
            ("MIT AND Apache-2.0 OR Zlib", ("or", [("and", [mit, apache]), zlib])),
            ("MIT OR Apache-2.0 AND Zlib", ("or", [mit, ("and", [apache, zlib])])),
            ("(MIT OR Apache-2.0) AND Zlib", ("and", [("or", [mit, apache]), zlib])),
            ("((MIT))", mit),
            ("(MIT AND (Apache-2.0 OR (Zlib)))", ("and", [mit, ("or", [apache, zlib])])),
            ("MIT/Apache-2.0 AND Zlib", ("or", [mit, ("and", [apache, zlib])])),
        ):
            with self.subTest(expression=expression):
                self.assertEqual(check_licenses.parse_expression(expression), tree)

    def test_operators_are_read_in_any_case_and_ids_keep_theirs(self):
        self.assertEqual(check_licenses.parse_expression("mit or apache-2.0"), ("or", [atom("mit"), atom("apache-2.0")]))
        self.assertEqual(check_licenses.parse_expression("MIT and Zlib"), ("and", [atom("MIT"), atom("Zlib")]))

    def test_an_exception_belongs_to_the_id_before_it_and_is_kept_as_written(self):
        self.assertEqual(check_licenses.parse_expression("GPL-2.0-only WITH Classpath-exception-2.0"),
                         atom("GPL-2.0-only", "Classpath-exception-2.0"))
        self.assertEqual(check_licenses.parse_expression("GPL-2.0+ with gpl-2.0 OR MIT"),
                         ("or", [atom("GPL-2.0-or-later", "gpl-2.0"), atom("MIT")]))

    def test_every_error_the_parser_raises_says_what_is_wrong(self):
        for expression, message in (
            # Nothing where an id or a group must come.
            ("", "expression ends early"),
            ("MIT OR", "expression ends early"),
            ("MIT AND", "expression ends early"),
            ("MIT/", "expression ends early"),
            ("(MIT OR Apache-2.0 AND", "expression ends early"),
            # A group that is never closed.
            ("(MIT", "missing )"),
            ("((MIT)", "missing )"),
            # An operator or a closing parenthesis where an id must come, named in capitals.
            (")", "unexpected )"),
            ("()", "unexpected )"),
            ("AND MIT", "unexpected AND"),
            ("and MIT", "unexpected AND"),
            ("MIT AND AND Apache-2.0", "unexpected AND"),
            ("OR MIT", "unexpected OR"),
            ("MIT OR or MIT", "unexpected OR"),
            ("/", "unexpected OR"),
            ("WITH Classpath-exception-2.0", "unexpected WITH"),
            ("with Classpath-exception-2.0", "unexpected WITH"),
            # WITH followed by anything but an exception id.
            ("MIT WITH", "WITH needs an exception id"),
            ("MIT WITH AND Apache-2.0", "WITH needs an exception id"),
            ("MIT WITH OR Apache-2.0", "WITH needs an exception id"),
            ("MIT WITH (Classpath-exception-2.0)", "WITH needs an exception id"),
            ("(MIT WITH)", "WITH needs an exception id"),
            ("MIT WITH with Classpath-exception-2.0", "WITH needs an exception id"),
            # A token left over after a whole expression, named as it is written.
            ("MIT)", "unexpected )"),
            ("MIT (Apache-2.0)", "unexpected ("),
            ("MIT Apache-2.0", "unexpected Apache-2.0"),
            ("mit apache-2.0", "unexpected apache-2.0"),
            ("MIT WITH Classpath-exception-2.0 extra", "unexpected extra"),
        ):
            with self.subTest(expression=expression):
                self.assertEqual(error_of(expression), message)


class EvaluateTests(unittest.TestCase):
    """MIT, Apache-2.0 and GPL-2.0-or-later are allowed here; GPL-2.0-only, EPL-1.0 and CDDL-1.0 are not."""

    def test_a_verdict_and_the_atoms_that_are_rejected(self):
        for expression, allowed, rejected in (
            ("MIT", True, ()),
            ("EPL-1.0", False, ("EPL-1.0",)),
            # A choice needs one allowed option, and then reports nothing rejected.
            ("MIT OR GPL-2.0-only", True, ()),
            ("GPL-2.0-only OR EPL-1.0", False, ("GPL-2.0-only", "EPL-1.0")),
            # A conjunction needs every part, and reports each rejected one once.
            ("MIT AND Apache-2.0", True, ()),
            ("MIT AND GPL-2.0-only", False, ("GPL-2.0-only",)),
            ("EPL-1.0 AND MIT AND EPL-1.0", False, ("EPL-1.0",)),
            # An exception never turns a rejected license into an allowed one, and is reported with it.
            ("GPL-2.0-only WITH Classpath-exception-2.0", False, ("GPL-2.0-only WITH Classpath-exception-2.0",)),
            ("MIT WITH Classpath-exception-2.0", True, ()),
            ("GPL-2.0-only WITH Classpath-exception-2.0 OR MIT", True, ()),
            # Nested groups: what an allowed choice leaves out stays out of the expression around it.
            ("(GPL-2.0-only OR MIT) AND EPL-1.0", False, ("EPL-1.0",)),
            ("((GPL-2.0-only OR EPL-1.0) AND MIT) OR (CDDL-1.0 AND (MIT OR Apache-2.0))", False,
             ("GPL-2.0-only", "EPL-1.0", "CDDL-1.0")),
            # The legacy slash is a choice, and deprecated ids are read as the current ones.
            ("MIT/GPL-2.0-only", True, ()),
            ("GPL-2.0/EPL-1.0", False, ("GPL-2.0-only", "EPL-1.0")),
            ("GPL-2.0+", True, ()),
            # Ids are compared in any case; a rejected one is reported as it is written.
            ("epl-1.0 and mit", False, ("epl-1.0",)),
        ):
            with self.subTest(expression=expression):
                self.assertEqual(evaluated(expression), (allowed, frozenset(rejected)))


if __name__ == "__main__":
    unittest.main()
