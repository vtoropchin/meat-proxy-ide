; Определения
(class_declaration name: (identifier) @def.class)
(class name: (identifier) @def.class)
(function_declaration name: (identifier) @def.function)
(generator_function_declaration name: (identifier) @def.function)
(method_definition name: (property_identifier) @def.method)
(field_definition property: (property_identifier) @def.property)
(program (lexical_declaration (variable_declarator name: (identifier) @def.function value: [(arrow_function) (function_expression)])))
(program (export_statement (lexical_declaration (variable_declarator name: (identifier) @def.function value: [(arrow_function) (function_expression)]))))
(program (lexical_declaration (variable_declarator name: (identifier) @def.constant)))
(program (variable_declaration (variable_declarator name: (identifier) @def.constant)))
(program (export_statement (lexical_declaration (variable_declarator name: (identifier) @def.constant))))
(pair key: (property_identifier) @def.property)

; Использования
(call_expression function: (identifier) @ref.function)
(call_expression function: (member_expression property: (property_identifier) @ref.method))
(new_expression constructor: (identifier) @ref.class)
(new_expression constructor: (member_expression property: (property_identifier) @ref.class))
(class_heritage (identifier) @ref.class)
(member_expression property: (property_identifier) @ref.property)
(member_expression object: (identifier) @ref.class (#match? @ref.class "^[A-Z]"))

; Локальные переменные функций
(variable_declarator name: (identifier) @local.def)
(formal_parameters (identifier) @local.def)
(formal_parameters (assignment_pattern left: (identifier) @local.def))
(formal_parameters (rest_pattern (identifier) @local.def))
(arrow_function parameter: (identifier) @local.def)
(catch_clause parameter: (identifier) @local.def)
(identifier) @local.ref
((identifier) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
