; Уточнение highlights.scm tree-sitter-dotenv (идёт после него: побеждает последний паттерн).
; Ключ — свойство, подстановка `$NAME` / `${NAME}` — константа, чтобы выделялась внутри строки.
(assignment key: (identifier) @property)
(variable "$" @constant)
(variable (identifier) @constant)
