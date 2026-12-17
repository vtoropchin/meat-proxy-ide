; Запрос подсветки MeatProxyIDE: у tree-sitter-gitignore своего нет.
(comment) @comment
(pattern) @string
(negation) @keyword
[(directory_separator) (directory_separator_escaped)] @operator
[(wildcard_char_single) (wildcard_chars) (wildcard_chars_allow_slash)] @constant
(bracket_expr) @constant
(bracket_expr (_) @constant)
