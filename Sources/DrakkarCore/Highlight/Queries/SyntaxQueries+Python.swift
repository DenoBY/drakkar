extension SyntaxQueries {
    /// Colours for Python: decorators, docstrings, built-in functions and types, `,` and
    /// escapes as keywords; calls and attributes keep the text's colour.
    ///
    /// A built-in name is coloured wherever it is not a parameter, an attribute or a keyword argument:
    /// without scopes a local `id` reads as the built-in.
    static let python = #"""
        ((identifier) @magic (#match? @magic "^__.+__$"))
        ((identifier) @self (#any-of? @self "self" "cls"))

        [
          "and" "as" "assert" "async" "await" "break" "case" "class" "continue" "def" "del" "elif" "else"
          "except" "finally" "for" "from" "global" "if" "import" "in" "is" "lambda" "match" "nonlocal" "not"
          "or" "pass" "raise" "return" "try" "type" "while" "with" "yield"
        ] @keyword
        [(none) (true) (false)] @keyword
        "," @keyword

        (decorator "@" @metadata)
        (decorator [(identifier) (attribute)] @metadata)
        (decorator (call function: (_) @metadata))
        (decorator (attribute attribute: (identifier) @metadata))
        (decorator (call function: (attribute attribute: (identifier) @metadata)))

        (function_definition name: (identifier) @function)
        (keyword_argument name: (identifier) @parameter)

        (parameters (identifier) @plain)
        (typed_parameter . (identifier) @plain)
        (default_parameter name: (identifier) @plain)
        (typed_default_parameter name: (identifier) @plain)
        (attribute attribute: (identifier) @plain)
        ((identifier) @builtin
          (#any-of? @builtin "abs" "aiter" "all" "anext" "any" "ascii" "bin" "bool" "breakpoint" "bytearray"
            "bytes" "callable" "chr" "classmethod" "compile" "complex" "delattr" "dict" "dir" "divmod" "enumerate"
            "eval" "exec" "filter" "float" "format" "frozenset" "getattr" "globals" "hasattr" "hash" "help" "hex"
            "id" "input" "int" "isinstance" "issubclass" "iter" "len" "list" "locals" "map" "max" "memoryview"
            "min" "next" "object" "oct" "open" "ord" "pow" "print" "property" "range" "repr" "reversed" "round"
            "set" "setattr" "slice" "sorted" "staticmethod" "str" "sum" "super" "tuple" "type" "vars" "zip"))

        [(integer) (float)] @number
        (comment) @comment
        (module . (expression_statement (string) @doc-comment))
        (class_definition body: (block . (expression_statement (string) @doc-comment)))
        (function_definition body: (block . (expression_statement (string) @doc-comment)))
        (string) @string
        [(escape_sequence) (escape_interpolation)] @keyword
        (interpolation) @plain
        """#
}
