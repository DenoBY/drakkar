extension SyntaxQueries {
    static let javascript = javascriptBase + jsx
    static let typescript = javascriptBase + typescriptExtras
    static let tsx = typescript + jsx

    /// What JavaScript, TypeScript and TSX share: TypeScript's grammar extends JavaScript's.
    private static let javascriptBase = #"""
        (this) @self

        [
          "as" "async" "await" "break" "case" "catch" "class" "const" "continue" "debugger" "default" "delete"
          "do" "else" "export" "extends" "finally" "for" "from" "function" "get" "if" "import" "in" "instanceof"
          "let" "new" "of" "return" "set" "static" "switch" "throw" "try" "typeof" "var" "void" "while" "with"
          "yield"
        ] @keyword
        [(true) (false) (null) (undefined) (super)] @keyword
        ((identifier) @keyword (#any-of? @keyword "NaN" "Infinity"))

        (function_declaration name: (identifier) @function)
        (generator_function_declaration name: (identifier) @function)
        (function_expression name: (identifier) @function)
        (method_definition name: [(property_identifier) (private_property_identifier)] @function)
        (variable_declarator name: (identifier) @function value: [(arrow_function) (function_expression)])

        (number) @number
        (comment) @comment
        [(string) (template_string) (regex)] @string
        (template_substitution) @plain
        """#

    private static let typescriptExtras = #"""
        [
          "abstract" "asserts" "declare" "enum" "implements" "infer" "interface" "is" "keyof" "module"
          "namespace" "override" "private" "protected" "public" "readonly" "satisfies" "type"
        ] @keyword
        (predefined_type) @keyword

        (function_signature name: (identifier) @function)
        (method_signature name: (property_identifier) @function)
        (abstract_method_signature name: (property_identifier) @function)
        """#

    /// Tags as keywords and attributes as parameters, the way HTML is coloured.
    private static let jsx = #"""
        (jsx_opening_element name: (_) @keyword)
        (jsx_closing_element name: (_) @keyword)
        (jsx_self_closing_element name: (_) @keyword)
        (jsx_attribute (property_identifier) @parameter)
        (jsx_text) @plain
        """#
}
