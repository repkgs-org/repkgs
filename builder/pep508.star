# The subset of PEP 508 environment markers uv writes into uv.lock:
#   python_version / python_full_version / sys_platform / platform_machine / … compared with
#   == != < <= > >= ~= in "not in", combined with and / or / not and parentheses.
# `vars` supplies the variable values (fetch/pypi.star builds it for our platform and python).
load("./conditions.star", "parse_condition")

# true when `marker` holds for `vars`
def evaluate(marker, vars):
    tokens = []
    comparison = []  # lhs, op and rhs, as far as they are read
    for m in re_find_all("('[^']*')|not in\\b|\\w+|[()]|===|[=!<>~]=|[<>]", marker):
        token, literal = m
        if token in ("and", "or", "not", "(", ")"):
            if comparison:
                fail("pep508: cannot parse `%s`" % marker)
            tokens.append(token)
            continue
        if len(comparison) == 1:
            if literal or re_find("^\\w", token) and token not in ("in", "not in"):
                fail("pep508: cannot parse `%s`" % marker)
            comparison.append(token)
            continue
        if literal:
            comparison.append(token[1:-1])
        elif token == "platform_python_implementation":  # the one whose name differs from our key
            comparison.append(vars["implementation_cap"])
        elif token in vars:
            comparison.append(vars[token])
        else:
            fail("pep508: unknown marker variable %s in `%s`" % (token, marker))
        if len(comparison) == 3:
            tokens.append(compare(*comparison))
            comparison = []
    result = attempt(parse_condition, tokens)
    if comparison or not result.ok or result.value.next != len(tokens):
        fail("pep508: cannot parse `%s`" % marker)
    return result.value.value

# string operators always; ordering only between version-looking operands (PEP 440 release segments)
def compare(lhs, op, rhs):
    if op == "in":
        return lhs in rhs
    if op == "not in":
        return lhs not in rhs
    if not (re_find("^[0-9]", lhs) and re_find("^[0-9]", rhs)):
        return lhs == rhs if op == "==" else op == "!=" and lhs != rhs
    a = release(lhs)
    if op in ("==", "!=") and rhs.endswith(".*"):  # PEP 440 prefix match: == 3.14.* / != 3.14.*
        prefix = release(rhs.removesuffix(".*"))
        return (a[:len(prefix)] == prefix) == (op == "==")
    b = release(rhs)
    compatible = a[:len(b) - 1] == b[:-1]

    # shorter versions are zero-padded
    a, b = a + [0] * (len(b) - len(a)), b + [0] * (len(a) - len(b))
    if op == "~=":
        return a >= b and compatible
    return {"==": a == b, "!=": a != b, "<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b}.get(op, False)

# "3.14.7" -> [3, 14, 7]; a non-numeric tail in a component counts as 0 ("3.14.0rc1" -> [3, 14, 0])
def release(version):
    return [int((re_find("^[0-9]+", part) or ("0",))[0]) for part in version.split(".")]
