extension SyntaxQueries {
    /// Rust the way RustRover colours it: doc comments, attributes, lifetimes and labels, fields,
    /// constants in italic, `;` `,` and escapes as keywords; calls keep the text's colour.
    ///
    /// Without scopes a name in capitals stands for a constant: `LIMIT`, `Self::MAX`.
    static let rust = #"""
        [(self) (self_parameter)] @self
        ((type_identifier) @self (#eq? @self "Self"))

        [
          "as" "async" "await" "break" "const" "continue" "dyn" "else" "enum" "extern" "fn" "for" "if" "impl" "in"
          "let" "loop" "match" "mod" "move" "pub" "ref" "return" "static" "struct" "trait" "type" "unsafe" "use"
          "where" "while" "default" "gen" "macro_rules!" "raw" "union" "yield"
        ] @keyword
        [(boolean_literal) (crate) (super) (mutable_specifier) (primitive_type)] @keyword
        ((type_identifier) @keyword (#any-of? @keyword "String" "Option" "Result" "Vec" "Box"))
        ((identifier) @keyword (#any-of? @keyword "Some" "None" "Ok" "Err"))
        [";" ","] @keyword

        [(attribute_item) (inner_attribute_item)] @metadata
        [(lifetime) (label)] @lifetime

        (function_item name: (identifier) @function)
        (function_signature_item name: (identifier) @function)

        (const_item name: (identifier) @variable.italic)
        (static_item name: (identifier) @variable.italic)
        ((identifier) @variable.italic (#match? @variable.italic "^[A-Z][A-Z0-9_]+$"))
        (call_expression function: (field_expression field: (field_identifier) @plain))
        (generic_function function: (field_expression field: (field_identifier) @plain))
        (field_identifier) @variable

        [(integer_literal) (float_literal)] @number
        (shebang) @comment
        [
          (line_comment (outer_doc_comment_marker)) (line_comment (inner_doc_comment_marker))
          (block_comment (outer_doc_comment_marker)) (block_comment (inner_doc_comment_marker))
        ] @doc-comment
        [(line_comment) (block_comment)] @comment
        [(string_literal) (raw_string_literal) (char_literal)] @string
        (escape_sequence) @keyword
        """#
}
