extension SyntaxQueries {
    /// Swift in Darcula's colours: `///` doc comments, attributes as metadata, escapes as keywords.
    static let swift = #"""
        (self_expression) @self
        ((type_identifier) @self (#eq? @self "Self"))

        [
          "actor" "any" "as" "associatedtype" "async" "await" "borrowing" "break" "case" "class" "consume"
          "consuming" "continue" "convenience" "deinit" "didSet" "do" "dynamic" "each" "enum" "extension"
          "fileprivate" "final" "for" "func" "get" "guard" "if" "import" "in" "indirect" "infix" "init" "inout"
          "internal" "is" "isolated" "lazy" "let" "macro" "mutating" "nonisolated" "nonmutating" "open" "operator"
          "override" "package" "postfix" "precedencegroup" "prefix" "private" "protocol" "public" "repeat"
          "required" "return" "sending" "set" "some" "static" "struct" "subscript" "super" "switch" "try"
          "typealias" "unowned" "var" "weak" "while" "willSet" "unsafe"
        ] @keyword
        [
          (boolean_literal) (nil_literal) (catch_keyword) (default_keyword) (throw_keyword) (throws)
          (where_keyword) (else) (directive) (as_operator) (modify_specifier) (special_literal)
        ] @keyword
        ((simple_identifier) @keyword (#any-of? @keyword "defer" "fallthrough"))
        (attribute "@" @metadata . (user_type) @metadata)
        ((type_identifier) @keyword
          (#any-of? @keyword "Int" "Int8" "Int16" "Int32" "Int64" "UInt" "UInt8" "UInt16" "UInt32" "UInt64"
            "Double" "Float" "Bool" "String" "Character" "Void" "Never" "Any" "AnyObject"))

        (function_declaration (simple_identifier) @function)
        (protocol_function_declaration name: (simple_identifier) @function)

        [(integer_literal) (hex_literal) (oct_literal) (bin_literal) (real_literal)] @number
        (shebang_line) @comment
        ((comment) @doc-comment (#match? @doc-comment "^///([^/]|$)"))
        ((multiline_comment) @doc-comment (#match? @doc-comment "^/\\*\\*[^/]"))
        [(comment) (multiline_comment)] @comment
        [(line_string_literal) (multi_line_string_literal) (raw_string_literal) (regex_literal)] @string
        (str_escaped_char) @keyword
        [(interpolated_expression) (raw_str_interpolation)] @plain
        """#
}
