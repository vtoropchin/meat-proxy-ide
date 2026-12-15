(class_declaration name: (type_identifier) @def.class)
(protocol_declaration name: (type_identifier) @def.interface)
(typealias_declaration name: (type_identifier) @def.type)
(enum_entry name: (simple_identifier) @def.constant)
(class_body (function_declaration name: (simple_identifier) @def.method))
(enum_class_body (function_declaration name: (simple_identifier) @def.method))
(protocol_body (protocol_function_declaration name: (simple_identifier) @def.method))
(function_declaration name: (simple_identifier) @def.function)
(class_body (property_declaration (pattern bound_identifier: (simple_identifier) @def.property)))
(protocol_body (protocol_property_declaration (pattern bound_identifier: (simple_identifier) @def.property)))
(source_file (property_declaration (pattern bound_identifier: (simple_identifier) @def.constant)))

(call_expression (simple_identifier) @ref.function)
(call_expression (navigation_expression suffix: (navigation_suffix suffix: (simple_identifier) @ref.method)))
; Грамматика разбирает `a + s.f()` как вызов суммы: метод правого операнда.
(call_expression (_ rhs: (navigation_expression suffix: (navigation_suffix suffix: (simple_identifier) @ref.method))))
(navigation_expression suffix: (navigation_suffix suffix: (simple_identifier) @ref.property))
(user_type (type_identifier) @ref.type)
(inheritance_specifier inherits_from: (user_type (type_identifier) @ref.class))

(function_declaration (parameter name: (simple_identifier) @local.def))
(property_declaration (pattern bound_identifier: (simple_identifier) @local.def))
(simple_identifier) @local.ref
