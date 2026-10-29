extension SyntaxQueries {
    /// Colours for Go: type references, package names, the receiver, calls of
    /// functions of the package, built-in functions as keywords; a method call keeps the text's colour.
    ///
    /// Without scopes only what the syntax tells is coloured: the package of `context.Context`, not of
    /// `fmt.Printf`, whose `fmt` reads as any value; the receiver where it is declared.
    static let go = #"""
        [
          "break" "case" "chan" "const" "continue" "default" "defer" "else" "fallthrough" "for" "func" "go" "goto"
          "if" "import" "interface" "map" "package" "range" "return" "select" "struct" "switch" "type" "var"
        ] @keyword
        [(true) (false) (nil) (iota)] @keyword
        [";" ","] @keyword
        ((type_identifier) @keyword
          (#any-of? @keyword "any" "bool" "byte" "comparable" "complex64" "complex128" "error" "float32" "float64"
            "int" "int8" "int16" "int32" "int64" "rune" "string" "uint" "uint8" "uint16" "uint32" "uint64"
            "uintptr"))
        (type_spec name: (type_identifier) @plain)
        (type_alias name: (type_identifier) @plain)
        (type_identifier) @type-reference

        (package_clause (package_identifier) @package)
        (import_spec name: (package_identifier) @package)
        (qualified_type package: (package_identifier) @package)

        (function_declaration name: (identifier) @function)
        (method_declaration name: (field_identifier) @function)
        (method_elem name: (field_identifier) @function)
        (method_declaration receiver: (parameter_list (parameter_declaration name: (identifier) @receiver)))

        ((call_expression function: (identifier) @keyword)
          (#any-of? @keyword "append" "cap" "clear" "close" "complex" "copy" "delete" "imag" "len" "make" "max"
            "min" "new" "panic" "print" "println" "real" "recover"))
        (call_expression function: (identifier) @package-call)
        (call_expression function: (selector_expression field: (field_identifier) @plain))

        (const_spec name: (identifier) @variable.italic)
        (field_declaration name: (field_identifier) @variable)
        (selector_expression field: (field_identifier) @variable)
        (keyed_element key: (literal_element (identifier) @variable))

        [(int_literal) (float_literal) (imaginary_literal)] @number
        (comment) @comment
        [(interpreted_string_literal) (raw_string_literal) (rune_literal)] @string
        (escape_sequence) @keyword
        """#
}
