# Conditions with and, or, not and parentheses, for pep508.star. A caller cuts its text into tokens
# and compares, so only True, False, "and", "or", "not", "(" and ")" come here.

# The value of the tokens. not is before and, and before or. The first token that cannot follow ends
# the condition: `next` is its index, or the number of tokens when all of them belong to it
def parse_condition(tokens):
    # the open parentheses: what stood before each one
    stack = []

    # `ors or (ands and <the operand that comes>)`, and that one is turned over when `negate`
    ors, ands, negate = False, True, False
    operand = True  # an operand comes now, not and, or, )
    next = len(tokens)
    for i, t in enumerate(tokens):
        if operand and t == "not":
            negate = not negate
        elif operand and t == "(":
            stack.append((ors, ands, negate))
            ors, ands, negate = False, True, False
        elif operand and type(t) == "bool":
            ands = ands and t != negate
            negate = False
            operand = False
        elif operand:
            fail("no value before", repr(t))
        elif t == "and":
            operand = True
        elif t == "or":
            ors, ands = ors or ands, True
            operand = True
        elif t == ")" and stack:
            value = ors or ands
            ors, ands, negate = stack.pop()
            ands = ands and value != negate
            negate = False
        else:
            next = i
            break
    if operand:
        fail("no value at the end")
    if stack:
        fail("no ) at the end")
    return struct(value = ors or ands, next = next)
