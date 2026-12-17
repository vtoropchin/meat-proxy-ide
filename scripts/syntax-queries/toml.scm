; Запрос подсветки TOML MeatProxyIDE (вместо highlights.scm грамматики).
(comment) @comment

(pair [(bare_key) (quoted_key)] @property)
(pair (dotted_key [(bare_key) (quoted_key)] @property))
(pair (dotted_key (dotted_key [(bare_key) (quoted_key)] @property)))

(table [(bare_key) (quoted_key)] @type)
(table (dotted_key [(bare_key) (quoted_key)] @type))
(table (dotted_key (dotted_key [(bare_key) (quoted_key)] @type)))
(table_array_element [(bare_key) (quoted_key)] @type)
(table_array_element (dotted_key [(bare_key) (quoted_key)] @type))
(table_array_element (dotted_key (dotted_key [(bare_key) (quoted_key)] @type)))

(string) @string
(escape_sequence) @escape
(boolean) @boolean

[
  (integer)
  (float)
  (offset_date_time)
  (local_date_time)
  (local_date)
  (local_time)
] @number

"=" @operator
