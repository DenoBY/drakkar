extension SyntaxQueries {
    static let python = #"""
        ((identifier) @magic (#match? @magic "^__.+__$"))
        ((identifier) @self (#any-of? @self "self" "cls"))

        [
          "and" "as" "assert" "async" "await" "break" "case" "class" "continue" "def" "del" "elif" "else"
          "except" "finally" "for" "from" "global" "if" "import" "in" "is" "lambda" "match" "nonlocal" "not"
          "or" "pass" "raise" "return" "try" "type" "while" "with" "yield"
        ] @keyword
        [(none) (true) (false)] @keyword
        ((identifier) @keyword
          (#any-of? @keyword "int" "float" "str" "bool" "bytes" "dict" "list" "set" "tuple" "object" "complex"
            "frozenset"))

        (function_definition name: (identifier) @function)
        (keyword_argument name: (identifier) @parameter)

        [(integer) (float)] @number
        (comment) @comment
        (string) @string
        (interpolation) @plain
        """#
}
