Вендорная копия грамматики tree-sitter-gitignore (https://github.com/shunsambongi/tree-sitter-gitignore, MIT),
ревизия `f4685bf11ac466dd278449bcfe5fd014e94aa504`: `parser.c` и `tree_sitter/parser.h` без изменений
(внешнего сканера нет). У проекта нет Package.swift и запросов подсветки; в организациях tree-sitter и
tree-sitter-grammars грамматики gitignore нет. Запрос подсветки свой — `queries/highlights.scm`;
встраивает его `scripts/generate-syntax-queries.sh`. Обновление: заменить файлы из новой ревизии.
