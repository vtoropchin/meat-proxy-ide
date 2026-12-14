; Уточнение highlights.scm tree-sitter-make (идёт после него: побеждает последний паттерн).
; Все цели выделяются, а не только стандартные.
(targets (word) @function)
; `$@`, `$<`, `$^` и `$(...)` — цветом переменной вместе с `$`.
(variable_reference "$" @constant)
(automatic_variable) @constant
(automatic_variable ["@" "%" "<" "?" "^" "+" "/" "*" "D" "F"] @constant)
(automatic_variable ["$" "$$"] @constant)
; Текст сообщений `$(error …)`, `$(warning …)`, `$(info …)` — строка, как остальной текст.
(function_call (arguments (text) @string))
