extension SyntaxQueries {
    static let go = #"""
        [
          "break" "case" "chan" "const" "continue" "default" "defer" "else" "fallthrough" "for" "func" "go" "goto"
          "if" "import" "interface" "map" "package" "range" "return" "select" "struct" "switch" "type" "var"
        ] @keyword
        [(true) (false) (nil) (iota)] @keyword
        ((type_identifier) @keyword
          (#any-of? @keyword "any" "bool" "byte" "complex64" "complex128" "error" "float32" "float64" "int" "int8"
            "int16" "int32" "int64" "rune" "string" "uint" "uint8" "uint16" "uint32" "uint64" "uintptr"))

        (function_declaration name: (identifier) @function)
        (method_declaration name: (field_identifier) @function)

        [(int_literal) (float_literal) (imaginary_literal)] @number
        (comment) @comment
        [(interpreted_string_literal) (raw_string_literal) (rune_literal)] @string
        """#
}
