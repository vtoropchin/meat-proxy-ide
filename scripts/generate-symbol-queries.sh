#!/bin/sh
# Генерирует Sources/Syntax/SymbolQueries.swift из scripts/syntax-queries/symbols/<язык>.scm.
# Запросы индекса символов свои (не tags.scm грамматик): у upstream они неполны и расходятся по
# соглашениям. Захваты: @def.<вид>/@ref.<вид> — узел имени; @local.def/@local.ref — локальные
# переменные функций. Запросы встраиваются строками: `make app` копирует только исполняемый файл.
# Запуск после правки .scm: sh scripts/generate-symbol-queries.sh
set -eu
cd "$(dirname "$0")/.."
out=Sources/Syntax/SymbolQueries.swift
dir=scripts/syntax-queries/symbols

{
    echo '// Сгенерировано scripts/generate-symbol-queries.sh — не править вручную.'
    echo '// Источник: scripts/syntax-queries/symbols/*.scm.'
    echo ''
    echo 'enum SymbolQueries {'
    for name in php typescript javascript go rust python swift; do
        f=$dir/$name.scm
        [ -f "$f" ] || { echo "missing $f"; exit 1; }
        if grep -q '"""##' "$f"; then echo "unsupported delimiter in $f"; exit 1; fi
        printf '    static let %s = ##"""\n' "$name"
        cat "$f"
        printf '"""##\n\n'
    done
    echo '}'
} > "$out"
echo "Wrote $out"
