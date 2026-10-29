extension SyntaxQueries {
    /// C# in Darcula's colours: `///` doc comments, attributes as metadata, escapes as keywords.
    static let csharp = #"""
        "this" @self

        [
          "abstract" "as" "async" "await" "base" "break" "case" "catch" "checked" "class" "const" "continue"
          "default" "delegate" "do" "else" "enum" "event" "explicit" "extern" "finally" "fixed" "for" "foreach"
          "get" "goto" "if" "implicit" "in" "init" "interface" "internal" "is" "lock" "namespace" "new" "operator"
          "out" "override" "params" "partial" "private" "protected" "public" "readonly" "record" "ref" "required"
          "return" "sealed" "set" "sizeof" "stackalloc" "static" "struct" "switch" "throw" "try" "typeof"
          "unchecked" "unsafe" "using" "var" "virtual" "volatile" "when" "where" "while" "with" "yield" "add"
          "alias" "from" "global" "let" "notnull" "remove" "select"
          "#if" "#elif" "#else" "#endif" "#region" "#endregion" "#define" "#undef" "#pragma" "#nullable"
        ] @keyword
        [(boolean_literal) (null_literal) (predefined_type) (implicit_type) (modifier)] @keyword

        (attribute name: (_) @metadata)

        (method_declaration name: (identifier) @function)
        (local_function_statement name: (identifier) @function)
        (constructor_declaration name: (identifier) @function)

        [(integer_literal) (real_literal)] @number
        ((comment) @doc-comment (#match? @doc-comment "^///([^/]|$)"))
        (comment) @comment
        [
          (string_literal) (verbatim_string_literal) (raw_string_literal) (interpolated_string_expression)
          (character_literal)
        ] @string
        (escape_sequence) @keyword
        (interpolation) @plain
        """#

    /// Command names in their own colour, the shebang and heredoc markers bold, as in Darcula.
    static let shell = #"""
        [
          "if" "then" "else" "elif" "fi" "for" "while" "until" "do" "done" "case" "esac" "in" "function" "select"
          "local" "export" "readonly" "declare" "typeset" "unset"
        ] @keyword
        (command_name (word) @keyword
          (#any-of? @keyword "return" "break" "continue" "set" "shift" "exit" "source" "alias" "time" "true"
            "false"))
        (command_name (word) @shell-command)

        (function_definition name: (word) @function)

        (number) @number
        ((program . (comment) @comment.bold) (#match? @comment.bold "^#!"))
        (comment) @comment
        (heredoc_redirect ["<<" "<<-"] @keyword.bold)
        [(heredoc_start) (heredoc_end)] @keyword.bold
        [(string) (raw_string) (ansi_c_string) (heredoc_body)] @string
        (string [(simple_expansion) (expansion) (command_substitution) (arithmetic_expansion)] @plain)
        (heredoc_body [(simple_expansion) (expansion) (command_substitution) (arithmetic_expansion)] @plain)
        """#

    /// Lua in Darcula's colours: the shebang a comment, `<const>` and escapes as keywords.
    static let lua = #"""
        ((identifier) @self (#eq? @self "self"))

        [
          "and" "do" "else" "elseif" "end" "for" "function" "goto" "if" "in" "local" "not" "or" "repeat"
          "return" "then" "until" "while" "global"
        ] @keyword
        [(nil) (true) (false) (break_statement)] @keyword
        (variable_list attribute: (attribute) @keyword)

        (function_declaration name: (identifier) @function)
        (function_declaration name: (dot_index_expression field: (identifier) @function))
        (function_declaration name: (method_index_expression method: (identifier) @function))

        (number) @number
        (hash_bang_line) @comment
        (comment) @comment
        (string) @string
        (escape_sequence) @keyword
        """#
}
