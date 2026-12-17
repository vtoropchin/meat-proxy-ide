#!/bin/sh
# Генерирует Sources/Syntax/HighlightQueries.swift из queries/highlights.scm грамматик tree-sitter,
# закреплённых в Package.swift. Запросы встраиваются в бинарь строками: `make app` копирует
# только исполняемый файл, ресурсные бундлы SwiftPM в .app не попадают.
# Запуск после смены версии грамматики: swift package resolve && sh scripts/generate-syntax-queries.sh
set -eu
cd "$(dirname "$0")/.."
c=.build/checkouts
out=Sources/Syntax/HighlightQueries.swift

# Путь запроса: `scripts/...` и `Sources/...` — файл репозитория (вендорная грамматика и уточнения запросов), иначе — checkout.
src() {
    case $1 in scripts/* | Sources/*) echo "$1" ;; *) echo "$c/$1" ;; esac
}

emit() {
    # $1 — имя свойства, далее — файлы запросов (склеиваются). Для узла, который захватывают
    # несколько паттернов, побеждает последний: базовый запрос идёт первым, уточняющий — за ним.
    name=$1; shift
    for f in "$@"; do
        [ -f "$(src "$f")" ] || { echo "missing $(src "$f") (run swift package resolve)"; exit 1; }
        if grep -q '"""##' "$(src "$f")"; then echo "unsupported delimiter in $f"; exit 1; fi
    done
    printf '    static let %s = ##"""\n' "$name"
    for f in "$@"; do
        printf '; ---- %s\n' "$f"
        cat "$(src "$f")"
        printf '\n'
    done
    printf '"""##\n\n'
}

{
    echo '// Сгенерировано scripts/generate-syntax-queries.sh — не править вручную.'
    echo '// Источник: queries/highlights.scm грамматик tree-sitter (лицензия MIT), версии — в Package.swift.'
    echo ''
    echo 'enum HighlightQueries {'
    emit php tree-sitter-php/queries/highlights.scm
    emit typescript tree-sitter-javascript/queries/highlights.scm tree-sitter-typescript/queries/highlights.scm
    emit tsx tree-sitter-javascript/queries/highlights.scm tree-sitter-javascript/queries/highlights-jsx.scm tree-sitter-typescript/queries/highlights.scm
    emit javascript tree-sitter-javascript/queries/highlights.scm tree-sitter-javascript/queries/highlights-jsx.scm
    emit html tree-sitter-html/queries/highlights.scm
    emit css tree-sitter-css/queries/highlights.scm
    emit rust tree-sitter-rust/queries/highlights.scm
    emit go tree-sitter-go/queries/highlights.scm
    emit python tree-sitter-python/queries/highlights.scm
    emit swift tree-sitter-swift/queries/highlights.scm
    emit sql tree-sitter-sql/queries/highlights.scm
    emit yaml tree-sitter-yaml/queries/highlights.scm
    emit markdown tree-sitter-markdown/tree-sitter-markdown/queries/highlights.scm
    emit markdownInline tree-sitter-markdown/tree-sitter-markdown-inline/queries/highlights.scm
    emit bash tree-sitter-bash/queries/highlights.scm
    emit dotenv Sources/TreeSitterDotenv/queries/highlights.scm scripts/syntax-queries/dotenv.scm
    emit make Sources/TreeSitterMake/queries/highlights.scm scripts/syntax-queries/make.scm
    emit json tree-sitter-json/queries/highlights.scm scripts/syntax-queries/json.scm
    emit xml tree-sitter-xml/queries/xml/highlights.scm scripts/syntax-queries/xml.scm
    # Запрос upstream красит пару целиком как свойство, а ключи — как типы: свой запрос вместо него.
    emit toml scripts/syntax-queries/toml.scm
    emit java tree-sitter-java/queries/highlights.scm
    emit csharp tree-sitter-c-sharp/queries/highlights.scm
    emit gitignore Sources/TreeSitterGitignore/queries/highlights.scm
    echo '}'
} > "$out"
echo "Wrote $out"
