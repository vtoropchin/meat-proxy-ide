#!/bin/sh
# Проверка локализации (docs/localization.md):
#   1. Каталоги Support/Localization/*.xcstrings: валидный JSON, sourceLanguage en; у каждого ключа есть
#      перевод ru (state translated, непустой value; у plural — все формы one/few/many/other);
#      спецификаторы формата ключа и перевода совпадают.
#   2. Каждый литеральный ключ в Sources — String(localized: "…", table: "X") или
#      Text("…", tableName: "X") — есть в каталоге X. Интерполяции \(…) сопоставляются с %@, %lld, %lf…
#      Работает для литералов в одну строку (вызов может занимать несколько строк); String(localized:)
#      без table — ошибка. Многострочные литералы """ не проверяются.
# Работает и без единого каталога. Нужен системный python3 без зависимостей.
set -eu
cd "$(dirname "$0")/.."
command -v python3 >/dev/null 2>&1 || { echo "Localization check: python3 not found"; exit 1; }
exec python3 -I - <<'PY'
import glob, json, os, re, sys
from collections import Counter

CATALOGS = "Support/Localization"
SOURCES = "Sources"
PLURAL_FORMS = ("one", "few", "many", "other")
errors = []

def err(where, message):
    errors.append(f"{where}: {message}")

# ---- Каталоги ----------------------------------------------------------------------------------

SPEC = re.compile(r"%(?:\d+\$)?[-+#0 ]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfeEgGcCsSpaA%])")

def specs(text):
    found = Counter()
    for match in SPEC.finditer(text):
        kind = match.group(1)
        if kind == "%":
            continue
        found["d" if kind in "iDU" else kind.lower() if kind in "uUxXoO" else kind] += 1
    return found

def unit_ok(unit):
    return (
        isinstance(unit, dict)
        and unit.get("state") == "translated"
        and isinstance(unit.get("value"), str)
        and unit["value"].strip() != ""
    )

def localization_ok(loc, forbid_plural_gaps=True):
    """Перевод готов: stringUnit translated, либо все вариации (plural — все формы ru) готовы."""
    if not isinstance(loc, dict):
        return False
    if "stringUnit" in loc:
        return unit_ok(loc["stringUnit"])
    variations = loc.get("variations")
    if not isinstance(variations, dict) or not variations:
        return False
    for axis, forms in variations.items():
        if not isinstance(forms, dict) or not forms:
            return False
        if axis == "plural" and not all(form in forms for form in PLURAL_FORMS):
            return False
        if not all(localization_ok(form) for form in forms.values()):
            return False
    return True

catalog_keys = {}  # таблица -> множество ключей
files = sorted(glob.glob(os.path.join(CATALOGS, "*.xcstrings")))
key_count = 0
for path in files:
    table = os.path.splitext(os.path.basename(path))[0]
    try:
        with open(path, encoding="utf-8") as handle:
            catalog = json.load(handle)
    except (OSError, ValueError) as exc:
        err(path, f"invalid JSON: {exc}")
        continue
    if not isinstance(catalog, dict) or catalog.get("sourceLanguage") != "en":
        err(path, 'sourceLanguage must be "en"')
        continue
    strings = catalog.get("strings")
    if not isinstance(strings, dict):
        err(path, 'missing "strings" object')
        continue
    catalog_keys[table] = set(strings)
    for key, entry in strings.items():
        key_count += 1
        if not isinstance(entry, dict):
            err(path, f'"{key}": entry is not an object')
            continue
        if entry.get("shouldTranslate") is False:
            continue
        ru = (entry.get("localizations") or {}).get("ru")
        if not localization_ok(ru):
            err(path, f'"{key}": no complete ru translation (state translated, non-empty value, all plural forms)')
            continue
        if isinstance(ru, dict) and "stringUnit" in ru and specs(key) != specs(ru["stringUnit"]["value"]):
            err(path, f'"{key}": format specifiers differ in ru ("{ru["stringUnit"]["value"]}")')

# ---- Исходники ---------------------------------------------------------------------------------

def blank_comments(src):
    """Комментарии заменяются пробелами (смещения и переводы строк сохраняются); строки не трогаются."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c == '"':
            end = skip_string(src, i)
            out.append(src[i:end])
            i = end
        elif src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append("".join(ch if ch == "\n" else " " for ch in src[i:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)

def skip_string(src, i):
    """Индекс после закрывающей кавычки строки, начинающейся в i (с учётом \\( … ) и """ """)."""
    n = len(src)
    if src.startswith('"""', i):
        j = i + 3
        while j < n and not (src[j] == '"' and src.startswith('"""', j) and src[j - 1] != "\\"):
            j += 1
        return min(j + 3, n)
    j = i + 1
    while j < n:
        c = src[j]
        if c == "\\" and j + 1 < n:
            if src[j + 1] == "(":
                j = skip_parens(src, j + 1)
                continue
            j += 2
            continue
        if c == '"':
            return j + 1
        if c == "\n":
            return j
        j += 1
    return n

def skip_parens(src, i):
    """Индекс после ')' для '(' в i; строки внутри пропускаются."""
    depth, n = 0, len(src)
    j = i
    while j < n:
        c = src[j]
        if c == '"':
            j = skip_string(src, j)
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return n

ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", "\\": "\\", '"': '"', "'": "'"}

def literal_to_key(src, i):
    """(regex-источник ключа, ключ или None, индекс после литерала) для однострочного литерала в i."""
    if src.startswith('"""', i):
        return None
    end = skip_string(src, i)
    if end - 1 <= i or src[end - 1] != '"':
        return None
    body = src[i + 1 : end - 1]
    parts, literal, has_interpolation = [], [], False
    j = 0
    while j < len(body):
        c = body[j]
        if c == "\\" and j + 1 < len(body):
            nxt = body[j + 1]
            if nxt == "(":
                close = skip_parens(body, j + 1)
                has_interpolation = True
                parts.append(("text", "".join(literal)))
                literal = []
                parts.append(("arg", body[j + 2 : close - 1]))
                j = close
                continue
            if nxt == "u" and body.startswith("{", j + 2):
                close = body.find("}", j + 3)
                literal.append(chr(int(body[j + 3 : close], 16)))
                j = close + 1
                continue
            literal.append(ESCAPES.get(nxt, nxt))
            j += 2
            continue
        literal.append(c)
        j += 1
    parts.append(("text", "".join(literal)))
    if not has_interpolation:
        text = parts[0][1]
        return (None, text.replace("%", "%%"), end)
    pattern = ""
    for kind, value in parts:
        if kind == "text":
            pattern += re.escape(value.replace("%", "%%"))
        else:
            pattern += r"%(?:\d+\$)?(?:@|lld|ld|d|llu|lu|u|lf|f|\.\d+f|\.\d+lf)"
    return (re.compile(pattern), None, end)

def top_level_args(src, start, end):
    """Содержимое вызова между скобками разбирается на (метка, начало значения) аргументов верхнего уровня."""
    args, depth, j, arg_start = [], 0, start, start
    def push(a, b):
        text = src[a:b]
        match = re.match(r"\s*(?:([A-Za-z_]\w*)\s*:\s*)?", text)
        args.append((match.group(1), a + match.end()))
    while j < end:
        c = src[j]
        if c == '"':
            j = skip_string(src, j)
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c == "," and depth == 0:
            push(arg_start, j)
            arg_start = j + 1
        j += 1
    push(arg_start, end)
    return args

def line_of(src, offset):
    return src.count("\n", 0, offset) + 1

used = 0
CALL = re.compile(r"([A-Za-z_][\w.]*)\s*\(")
for root, _, names in os.walk(SOURCES):
    for name in sorted(names):
        if not name.endswith(".swift"):
            continue
        path = os.path.join(root, name)
        with open(path, encoding="utf-8") as handle:
            src = blank_comments(handle.read())
        for match in CALL.finditer(src):
            open_paren = match.end() - 1
            close = skip_parens(src, open_paren)
            args = top_level_args(src, open_paren + 1, close - 1)
            labels = {label: pos for label, pos in args if label}
            table_arg = labels.get("table") or labels.get("tableName")
            is_localized = match.group(1).split(".")[-1] == "String" and "localized" in labels
            first = labels["localized"] if is_localized else (args[0][1] if args and args[0][0] is None else None)
            if first is None or first >= len(src) or src[first] != '"':
                continue
            where = f"{path}:{line_of(src, first)}"
            if table_arg is None:
                if is_localized:
                    err(where, 'String(localized:) without table: (use table: "<Table>")')
                continue
            table_match = re.match(r'"(\w+)"', src[table_arg:])
            if not table_match:
                err(where, "table name must be a string literal")
                continue
            table = table_match.group(1)
            parsed = literal_to_key(src, first)
            if parsed is None:
                continue
            regex, key, _ = parsed
            used += 1
            if table not in catalog_keys:
                err(where, f'table "{table}" has no catalog {CATALOGS}/{table}.xcstrings')
                continue
            keys = catalog_keys[table]
            found = (key in keys) if regex is None else any(regex.fullmatch(k) for k in keys)
            if not found:
                shown = key if regex is None else src[first : skip_string(src, first)]
                err(where, f'key {shown!r} is not in {CATALOGS}/{table}.xcstrings')

if errors:
    print("Localization check failed:")
    for line in errors:
        print("  " + line)
    sys.exit(1)
print(f"Localization check passed: {len(files)} catalogs, {key_count} keys, {used} source literals.")
PY
