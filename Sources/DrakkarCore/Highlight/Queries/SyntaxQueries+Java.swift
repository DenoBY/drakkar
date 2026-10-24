extension SyntaxQueries {
    static let java = #"""
        (this) @self

        [
          "abstract" "assert" "break" "byte" "case" "catch" "char" "class" "continue" "default" "do" "double"
          "else" "enum" "extends" "final" "finally" "float" "for" "if" "implements" "import" "instanceof" "int"
          "interface" "long" "native" "new" "package" "permits" "private" "protected" "public" "record" "return"
          "sealed" "short" "static" "strictfp" "switch" "synchronized" "throw" "throws" "transient" "try"
          "volatile" "while" "yield"
        ] @keyword
        [(true) (false) (null_literal) (super) (void_type) (integral_type) (floating_point_type) (boolean_type)]
          @keyword
        ((type_identifier) @keyword (#eq? @keyword "var"))

        (method_declaration name: (identifier) @function)
        (constructor_declaration name: (identifier) @function)

        [
          (decimal_integer_literal) (hex_integer_literal) (octal_integer_literal) (binary_integer_literal)
          (decimal_floating_point_literal) (hex_floating_point_literal)
        ] @number
        [(line_comment) (block_comment)] @comment
        [(string_literal) (character_literal)] @string
        (string_interpolation) @plain
        """#

    static let kotlin = #"""
        (this_expression) @self

        [
          "abstract" "annotation" "as" "break" "catch" "class" "companion" "constructor" "continue" "crossinline"
          "do" "else" "enum" "expect" "external" "final" "finally" "for" "fun" "if" "import" "in" "infix" "init"
          "inline" "inner" "interface" "internal" "is" "lateinit" "noinline" "null" "object" "open" "operator"
          "out" "override" "package" "private" "protected" "public" "return" "sealed" "super" "suspend" "tailrec"
          "throw" "try" "typealias" "val" "var" "vararg" "when" "where" "while" "actual" "data" "by"
        ] @keyword
        [(boolean_literal) (property_modifier)] @keyword
        ((type_identifier) @keyword
          (#any-of? @keyword "Int" "Long" "Short" "Byte" "Double" "Float" "Boolean" "Char" "String" "Unit" "Any"
            "Nothing"))

        (function_declaration (simple_identifier) @function)
        (value_argument (simple_identifier) @parameter "=")

        [
          (integer_literal) (hex_literal) (bin_literal) (real_literal) (long_literal) (unsigned_literal)
        ] @number
        [(line_comment) (multiline_comment)] @comment
        [(string_literal) (character_literal)] @string
        [(interpolated_expression) (interpolated_identifier)] @plain
        """#
}
