extension SyntaxQueries {
    // JSX comes first: of two captures of one node the earlier wins, so `Provider` in
    // `<Context.Provider>` is a tag, not a property.
    static let javascript = jsx + javascriptBase + javascriptFields
    static let typescript = javascriptBase + typescriptExtras
    static let tsx = jsx + typescript

    /// What JavaScript, TypeScript and TSX share: TypeScript's grammar extends JavaScript's.
    ///
    /// As in Darcula, calls are functions — a call on a capitalised name static, in italic — and
    /// properties are variables; local variables keep the text's colour. Without scopes a
    /// capitalised object stands for a class: `Api.load()`, `Math.PI`.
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
        [";" ","] @keyword

        (decorator "@" @metadata)
        (decorator [(identifier) (member_expression)] @metadata)
        (decorator (member_expression property: (property_identifier) @metadata))
        (decorator (call_expression function: (_) @metadata))
        (decorator (call_expression function: (member_expression property: (property_identifier) @metadata)))

        (function_declaration name: (identifier) @function)
        (generator_function_declaration name: (identifier) @function)
        (function_expression name: (identifier) @function)
        (method_definition name: [(property_identifier) (private_property_identifier)] @function)
        (variable_declarator name: (identifier) @function value: [(arrow_function) (function_expression)])
        (pair key: (property_identifier) @function value: [(arrow_function) (function_expression)])

        (call_expression function: (identifier) @function)
        ((call_expression
          function: (member_expression
            object: (identifier) @_class
            property: [(property_identifier) (private_property_identifier)] @function.italic))
          (#match? @_class "^[A-Z]"))
        (call_expression
          function: (member_expression property: [(property_identifier) (private_property_identifier)] @function))

        ((member_expression object: (identifier) @_class property: (property_identifier) @variable.italic)
          (#match? @_class "^[A-Z]"))
        (member_expression property: [(property_identifier) (private_property_identifier)] @variable)
        (pair key: (property_identifier) @variable)
        (pair_pattern key: (property_identifier) @variable)

        (number) @number
        (regex) @number
        (hash_bang_line) @comment
        ((comment) @doc-comment (#match? @doc-comment "^/\\*\\*[^/]"))
        (comment) @comment
        [(string) (template_string)] @string
        (escape_sequence) @keyword
        (template_substitution) @plain
        """#

    /// Class fields in JavaScript's grammar; TypeScript's names them differently.
    private static let javascriptFields = #"""
        (field_definition "static" property: [(property_identifier) (private_property_identifier)] @variable.italic)
        (field_definition property: [(property_identifier) (private_property_identifier)] @variable)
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

        (type_parameter name: (type_identifier) @type-parameter)

        (public_field_definition "static" name: [(property_identifier) (private_property_identifier)] @variable.italic)
        (public_field_definition name: [(property_identifier) (private_property_identifier)] @variable)
        (property_signature name: (property_identifier) @variable)
        (enum_body name: (property_identifier) @variable.italic)
        (enum_assignment name: (property_identifier) @variable.italic)
        """#

    /// Tags and attributes in the colours of markup.
    private static let jsx = #"""
        (jsx_opening_element name: (member_expression property: (property_identifier) @markup-tag))
        (jsx_closing_element name: (member_expression property: (property_identifier) @markup-tag))
        (jsx_self_closing_element name: (member_expression property: (property_identifier) @markup-tag))
        (jsx_opening_element name: (_) @markup-tag)
        (jsx_closing_element name: (_) @markup-tag)
        (jsx_self_closing_element name: (_) @markup-tag)
        (jsx_attribute (property_identifier) @markup-attr)
        (jsx_text) @plain
        """#

    /// The doc comment of JavaScript and TypeScript, `/** */`, parsed as JSDoc.
    static let javascriptInjections = #"""
        ((comment) @injection.content
          (#match? @injection.content "^/\\*\\*[^/]")
          (#set! injection.language "jsdoc"))
        """#
}
