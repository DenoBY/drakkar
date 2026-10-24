extension SyntaxQueries {
    static let php = #"""
        ((name) @magic (#match? @magic "^__"))
        ((variable_name) @self (#eq? @self "$this"))

        [
          "abstract" "and" "array" "as" "break" "case" "catch" "class" "clone" "const" "continue" "declare"
          "default" "do" "echo" "else" "elseif" "enddeclare" "endfor" "endforeach" "endif" "endswitch" "endwhile"
          "enum" "extends" "final" "finally" "fn" "for" "foreach" "function" "global" "goto" "if" "implements"
          "include" "include_once" "instanceof" "insteadof" "interface" "list" "match" "namespace" "new" "or"
          "print" "private" "protected" "public" "readonly" "require" "require_once" "return" "static" "switch"
          "throw" "trait" "try" "unset" "use" "while" "xor" "yield"
        ] @keyword
        [(boolean) (null) (primitive_type) (relative_scope) (cast_type)] @keyword
        ((name) @keyword (#any-of? @keyword "isset" "empty" "exit" "die" "var" "self" "parent"))

        (function_definition name: (name) @function)
        (method_declaration name: (name) @function)

        [(integer) (float)] @number
        (comment) @comment
        [(string) (encapsed_string) (heredoc) (nowdoc)] @string
        (encapsed_string [(string_content) (escape_sequence)] @string)
        (heredoc_body [(string_content) (escape_sequence)] @string)
        (encapsed_string (_) @plain)
        (heredoc_body (_) @plain)
        """#

    /// The HTML around `<?php … ?>`, parsed as one document.
    static let phpInjections = #"""
        ((text) @injection.content
          (#set! injection.language "html")
          (#set! injection.combined "true"))
        """#
}
