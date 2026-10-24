extension SyntaxQueries {
    static let rust = #"""
        [(self) (self_parameter)] @self
        ((type_identifier) @self (#eq? @self "Self"))

        [
          "as" "async" "await" "break" "const" "continue" "dyn" "else" "enum" "extern" "fn" "for" "if" "impl" "in"
          "let" "loop" "match" "mod" "move" "pub" "ref" "return" "static" "struct" "trait" "type" "unsafe" "use"
          "where" "while"
        ] @keyword
        [(boolean_literal) (crate) (super) (mutable_specifier) (primitive_type)] @keyword
        ((type_identifier) @keyword (#any-of? @keyword "String" "Option" "Result" "Vec" "Box"))
        ((identifier) @keyword (#any-of? @keyword "Some" "None" "Ok" "Err"))

        (function_item name: (identifier) @function)
        (function_signature_item name: (identifier) @function)

        [(integer_literal) (float_literal)] @number
        [(line_comment) (block_comment)] @comment
        [(string_literal) (raw_string_literal) (char_literal)] @string
        """#
}
