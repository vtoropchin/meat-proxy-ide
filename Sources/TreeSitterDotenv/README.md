Вендорная копия грамматики tree-sitter-dotenv v1.1.3 (https://github.com/pnx/tree-sitter-dotenv, MIT):
`parser.c`, `scanner.c` и заголовки без изменений. Свой Package.swift у проекта не подключает
`src/scanner.c` (внешний сканер), поэтому грамматика не линкуется как зависимость. Запросы
подсветки — `queries/highlights.scm` (там же, v1.1.3) плюс `scripts/syntax-queries/dotenv.scm`; встраивает их `scripts/generate-syntax-queries.sh`. Обновление: заменить файлы из нового тега.
