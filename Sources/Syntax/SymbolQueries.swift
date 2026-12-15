// Сгенерировано scripts/generate-symbol-queries.sh — не править вручную.
// Источник: scripts/syntax-queries/symbols/*.scm.

enum SymbolQueries {
    static let php = ##"""
; Определения
(namespace_definition name: (namespace_name) @def.namespace)
(class_declaration name: (name) @def.class)
(interface_declaration name: (name) @def.interface)
(trait_declaration name: (name) @def.trait)
(enum_declaration name: (name) @def.enum)
(function_definition name: (name) @def.function)
(method_declaration name: (name) @def.method)
(property_declaration (property_element (variable_name (name) @def.property)))
(const_declaration (const_element (name) @def.constant))
(enum_case name: (name) @def.constant)
(function_call_expression
  function: (name) @_fn
  arguments: (arguments . (argument (string (string_content) @def.constant)))
  (#eq? @_fn "define"))

; Использования
(object_creation_expression (name) @ref.class)
(object_creation_expression (qualified_name (name) @ref.class))
(base_clause (name) @ref.class)
(base_clause (qualified_name (name) @ref.class))
(class_interface_clause (name) @ref.class)
(class_interface_clause (qualified_name (name) @ref.class))
(use_declaration (name) @ref.class)
(named_type (name) @ref.class)
(named_type (qualified_name (name) @ref.class))
(scoped_call_expression scope: (name) @ref.class)
(scoped_call_expression scope: (qualified_name (name) @ref.class))
(scoped_property_access_expression scope: (name) @ref.class)
(class_constant_access_expression . (name) @ref.class)
(class_constant_access_expression (name) @ref.constant .)
(function_call_expression function: (name) @ref.function)
(function_call_expression function: (qualified_name (name) @ref.function))
(scoped_call_expression name: (name) @ref.method)
(member_call_expression name: (name) @ref.method)
(nullsafe_member_call_expression name: (name) @ref.method)
(member_access_expression name: (name) @ref.property)
(nullsafe_member_access_expression name: (name) @ref.property)
(scoped_property_access_expression name: (variable_name (name) @ref.property))

; Локальные переменные функций
(simple_parameter name: (variable_name (name) @local.def))
(variadic_parameter name: (variable_name (name) @local.def))
(property_promotion_parameter name: (variable_name (name) @local.def))
(assignment_expression left: (variable_name (name) @local.def))
(foreach_statement (pair (variable_name (name) @local.def)))
(foreach_statement (variable_name (name) @local.def))
(anonymous_function_use_clause (variable_name (name) @local.ref))
(variable_name (name) @local.ref)
((name) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
"""##

    static let typescript = ##"""
; Определения
(class_declaration name: (type_identifier) @def.class)
(abstract_class_declaration name: (type_identifier) @def.class)
(class name: (type_identifier) @def.class)
(interface_declaration name: (type_identifier) @def.interface)
(enum_declaration name: (identifier) @def.enum)
(enum_body name: (property_identifier) @def.constant)
(enum_assignment name: (property_identifier) @def.constant)
(type_alias_declaration name: (type_identifier) @def.type)
(internal_module name: (identifier) @def.namespace)
(module name: (identifier) @def.namespace)
(function_declaration name: (identifier) @def.function)
(generator_function_declaration name: (identifier) @def.function)
(function_signature name: (identifier) @def.function)
(method_definition name: (property_identifier) @def.method)
(method_signature name: (property_identifier) @def.method)
(abstract_method_signature name: (property_identifier) @def.method)
(public_field_definition name: (property_identifier) @def.property)
(property_signature name: (property_identifier) @def.property)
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
(extends_clause value: (identifier) @ref.class)
(type_identifier) @ref.type
(member_expression property: (property_identifier) @ref.property)
(member_expression object: (identifier) @ref.class (#match? @ref.class "^[A-Z]"))

; Локальные переменные функций
(variable_declarator name: (identifier) @local.def)
(required_parameter pattern: (identifier) @local.def)
(optional_parameter pattern: (identifier) @local.def)
(arrow_function parameter: (identifier) @local.def)
(catch_clause parameter: (identifier) @local.def)
(identifier) @local.ref
((identifier) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
"""##

    static let javascript = ##"""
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
"""##

    static let go = ##"""
(package_clause (package_identifier) @def.namespace)
(function_declaration name: (identifier) @def.function)
(method_declaration name: (field_identifier) @def.method)
(type_spec name: (type_identifier) @def.interface type: (interface_type))
(type_spec name: (type_identifier) @def.class type: (struct_type))
(type_spec name: (type_identifier) @def.type)
(field_declaration name: (field_identifier) @def.property)
(method_elem name: (field_identifier) @def.method)
(source_file (const_declaration (const_spec name: (identifier) @def.constant)))
(source_file (var_declaration (var_spec name: (identifier) @def.constant)))

(call_expression function: (identifier) @ref.function)
(call_expression function: (selector_expression field: (field_identifier) @ref.method))
(selector_expression field: (field_identifier) @ref.property)
(type_identifier) @ref.type
((identifier) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
"""##

    static let rust = ##"""
(struct_item name: (type_identifier) @def.class)
(enum_item name: (type_identifier) @def.enum)
(union_item name: (type_identifier) @def.class)
(type_item name: (type_identifier) @def.type)
(trait_item name: (type_identifier) @def.trait)
(mod_item name: (identifier) @def.namespace)
(impl_item body: (declaration_list (function_item name: (identifier) @def.method)))
(trait_item body: (declaration_list (function_item name: (identifier) @def.method)))
(function_item name: (identifier) @def.function)
(function_signature_item name: (identifier) @def.method)
(const_item name: (identifier) @def.constant)
(static_item name: (identifier) @def.constant)
(field_declaration name: (field_identifier) @def.property)
(enum_variant name: (identifier) @def.constant)

(call_expression function: (identifier) @ref.function)
(call_expression function: (field_expression field: (field_identifier) @ref.method))
(call_expression function: (scoped_identifier name: (identifier) @ref.function))
(field_expression field: (field_identifier) @ref.property)
(scoped_identifier path: (identifier) @ref.class (#match? @ref.class "^[A-Z]"))
(type_identifier) @ref.type
((identifier) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
"""##

    static let python = ##"""
(class_definition name: (identifier) @def.class)
(class_definition body: (block (function_definition name: (identifier) @def.method)))
(class_definition body: (block (decorated_definition (function_definition name: (identifier) @def.method))))
(function_definition name: (identifier) @def.function)
(module (expression_statement (assignment left: (identifier) @def.constant)))
(class_definition body: (block (expression_statement (assignment left: (identifier) @def.property))))

(call function: (identifier) @ref.function)
(call function: (attribute attribute: (identifier) @ref.method))
(class_definition superclasses: (argument_list (identifier) @ref.class))
(attribute attribute: (identifier) @ref.property)
(type (identifier) @ref.class)
((identifier) @ref.constant (#match? @ref.constant "^[A-Z][A-Z0-9_]*$"))
"""##

    static let swift = ##"""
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
"""##

}
