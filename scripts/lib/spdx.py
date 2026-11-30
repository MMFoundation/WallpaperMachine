"""The SPDX license expression grammar: tokens, ids, the parse tree, and its verdict under a policy."""
import re

# Deprecated SPDX spellings and the `+` suffix.
SPDX_ALIASES = {"gpl-2.0": "GPL-2.0-only", "gpl-3.0": "GPL-3.0-only", "lgpl-2.1": "LGPL-2.1-only",
                "lgpl-3.0": "LGPL-3.0-only", "agpl-3.0": "AGPL-3.0-only"}


class ExpressionError(ValueError):
    pass


def normalise_id(token):
    token = token.strip()
    if token.endswith("+"):
        base = token[:-1]
        return base if base.lower().endswith("-or-later") else f"{base}-or-later"
    return SPDX_ALIASES.get(token.lower(), token)


def tokens_of(expression):
    """SPDX tokens; the legacy `A/B` spelling Cargo manifests still use means `A OR B`."""
    result = []
    for token in re.findall(r"\(|\)|[^\s()]+", expression):
        parts = token.split("/") if token not in ("(", ")") else [token]
        for index, part in enumerate(parts):
            if index:
                result.append("OR")
            if part:
                result.append(part)
    return result


def parse_expression(expression):
    """Parse an SPDX expression into ("or"|"and", [nodes]) / ("atom", id, exception) tuples."""
    tokens = tokens_of(expression)
    position = 0

    def peek():
        return tokens[position].upper() if position < len(tokens) else None

    def advance():
        nonlocal position
        position += 1
        return tokens[position - 1]

    def primary():
        token = peek()
        if token is None:
            raise ExpressionError("expression ends early")
        if token == "(":
            advance()
            node = either()
            if peek() != ")":
                raise ExpressionError("missing )")
            advance()
            return node
        if token in (")", "AND", "OR", "WITH"):
            raise ExpressionError(f"unexpected {token}")
        identifier = normalise_id(advance())
        exception = None
        if peek() == "WITH":
            advance()
            if peek() in (None, "(", ")", "AND", "OR", "WITH"):
                raise ExpressionError("WITH needs an exception id")
            exception = advance()
        return ("atom", identifier, exception)

    def both():
        nodes = [primary()]
        while peek() == "AND":
            advance()
            nodes.append(primary())
        return nodes[0] if len(nodes) == 1 else ("and", nodes)

    def either():
        nodes = [both()]
        while peek() == "OR":
            advance()
            nodes.append(both())
        return nodes[0] if len(nodes) == 1 else ("or", nodes)

    node = either()
    if position != len(tokens):
        raise ExpressionError(f"unexpected {tokens[position]}")
    return node


def evaluate(node, allowed):
    """(allowed, rejected atoms) under `allowed`, the lower-case ids a policy accepts.

    An exception never turns a rejected license into an allowed one.
    """
    if node[0] == "atom":
        _, identifier, exception = node
        if identifier.lower() in allowed:
            return True, frozenset()
        return False, frozenset({identifier + (f" WITH {exception}" if exception else "")})
    results = [evaluate(child, allowed) for child in node[1]]
    rejected = frozenset().union(*(atoms for _, atoms in results))
    if node[0] == "or":
        return any(ok for ok, _ in results), (frozenset() if any(ok for ok, _ in results) else rejected)
    return all(ok for ok, _ in results), rejected
