extension SyntaxQueries {
    static let c = #"""
        [
          "auto" "break" "case" "const" "constexpr" "continue" "default" "do" "else" "enum" "extern" "for" "goto"
          "if" "inline" "long" "register" "restrict" "return" "short" "signed" "sizeof" "static" "struct"
          "switch" "typedef" "union" "unsigned" "volatile" "while"
        ] @keyword
        """# + cShared

    static let cpp = #"""
        (this) @self

        [
          "break" "case" "catch" "class" "const" "constexpr" "continue" "decltype" "default" "delete" "do" "else"
          "enum" "explicit" "extern" "final" "for" "friend" "goto" "if" "inline" "long" "mutable" "namespace"
          "new" "noexcept" "operator" "override" "private" "protected" "public" "register" "restrict" "return"
          "short" "signed" "sizeof" "static" "struct" "switch" "template" "throw" "try" "typedef" "typename"
          "union" "unsigned" "using" "virtual" "volatile" "while" "co_await" "co_return" "co_yield" "concept"
          "consteval" "constinit" "requires" "static_assert"
        ] @keyword
        (auto) @keyword
        ((identifier) @keyword
          (#any-of? @keyword "static_cast" "dynamic_cast" "reinterpret_cast" "const_cast"))

        (function_definition
          declarator: (function_declarator
            declarator: [(field_identifier) (destructor_name) (operator_name)] @function))
        (function_definition
          declarator: (function_declarator declarator: (qualified_identifier name: (_) @function)))
        (raw_string_literal) @string
        """# + cShared

    /// What C++ takes from C: its grammar extends C's.
    ///
    /// Macros, fields and escapes in their own colours; without scopes a name in capitals stands for a macro.
    private static let cShared = #"""
        [
          "#define" "#elif" "#else" "#endif" "#if" "#ifdef" "#ifndef" "#include" (preproc_directive)
        ] @keyword
        [(primitive_type) (true) (false) (null)] @keyword

        (function_definition declarator: (function_declarator declarator: (identifier) @function))
        (function_definition
          declarator: (pointer_declarator declarator: (function_declarator declarator: (identifier) @function)))

        [(preproc_def name: (_) @macro) (preproc_function_def name: (_) @macro)]
        ((identifier) @macro (#match? @macro "^[A-Z][A-Z0-9_]+$"))
        (function_declarator declarator: (field_identifier) @plain)
        (call_expression function: (field_expression field: (field_identifier) @plain))
        (field_identifier) @variable

        (number_literal) @number
        (comment) @comment
        [(string_literal) (char_literal) (system_lib_string)] @string
        (escape_sequence) @keyword
        """#
}
