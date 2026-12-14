Вендорная копия грамматики tree-sitter-make (https://github.com/alemuller/tree-sitter-make, MIT),
ревизия `a4b9187417d6be349ee5fd4b6e77b4172c6827dd`: `parser.c` и `tree_sitter/parser.h` без изменений
(внешнего сканера нет). У проекта нет Package.swift, поэтому грамматика не подключается как
зависимость. Запросы подсветки — `queries/highlights.scm` той же ревизии плюс
`scripts/syntax-queries/make.scm`; встраивает их `scripts/generate-syntax-queries.sh`.
Обновление: заменить файлы из новой ревизии.
