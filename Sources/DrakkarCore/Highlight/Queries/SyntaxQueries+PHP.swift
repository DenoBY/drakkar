extension SyntaxQueries {
    /// Variables and fields as variables, constants and static members italic, calls as functions,
    /// `;` `,` and escapes as keywords, `/** */` as a doc comment.
    static let php = #"""
        ((variable_name) @self (#eq? @self "$this"))
        ([
          (method_declaration name: (name) @magic)
          (function_definition name: (name) @magic)
          (member_call_expression name: (name) @magic)
          (nullsafe_member_call_expression name: (name) @magic)
          (scoped_call_expression name: (name) @magic)
        ] (#match? @magic "^__"))

        [
          "abstract" "and" "array" "as" "break" "case" "catch" "class" "clone" "const" "continue" "declare"
          "default" "do" "echo" "else" "elseif" "enddeclare" "endfor" "endforeach" "endif" "endswitch" "endwhile"
          "enum" "extends" "final" "finally" "fn" "for" "foreach" "function" "global" "goto" "if" "implements"
          "include" "include_once" "instanceof" "insteadof" "interface" "list" "match" "namespace" "new" "or"
          "print" "private" "protected" "public" "readonly" "require" "require_once" "return" "static" "switch"
          "throw" "trait" "try" "unset" "use" "while" "xor" "yield" "yield from" "exit"
        ] @keyword
        [(php_tag) (php_end_tag) (boolean) (null) (primitive_type) (relative_scope) (cast_type)] @keyword
        ((name) @keyword (#any-of? @keyword "isset" "empty" "exit" "die" "var" "self" "parent" "static"))
        (class_constant_access_expression (name) @keyword (#eq? @keyword "class"))
        [";" ","] @keyword
        (dynamic_variable_name "$" @keyword)
        (escape_sequence) @keyword

        (attribute_group ["#[" "]"] @metadata)
        (attribute [(name) (qualified_name)] @metadata)
        (argument name: (name) @named-argument)

        (function_definition name: (name) @function)
        (method_declaration name: (name) @function)
        (function_call_expression
          function: [(name) @function (qualified_name (name) @function) (relative_name (name) @function)])
        [
          (member_call_expression name: (name) @function)
          (nullsafe_member_call_expression name: (name) @function)
        ]
        (scoped_call_expression name: (name) @function.italic)

        (scoped_property_access_expression name: (variable_name) @variable.italic)
        (property_declaration (static_modifier) (property_element name: (variable_name) @variable.italic))
        (variable_name) @variable
        [
          (member_access_expression name: (name) @variable)
          (nullsafe_member_access_expression name: (name) @variable)
        ]
        (class_constant_access_expression (_) (name) @variable.italic)
        (const_element (name) @variable.italic)
        (enum_case name: (name) @variable.italic)
        (primary_expression/name) @variable.italic

        [(integer) (float)] @number
        ((comment) @doc-comment (#match? @doc-comment "^/\\*\\*[^/]"))
        (comment) @comment
        [(string) (encapsed_string) (heredoc) (nowdoc)] @string
        (encapsed_string (string_content) @string)
        (heredoc_body (string_content) @string)
        (encapsed_string (_) @plain)
        (heredoc_body (_) @plain)
        """#

    /// The HTML around `<?php … ?>`, parsed as one document.
    static let phpHTML = #"""
        ((text) @injection.content (#set! injection.language "html"))
        """#

    /// PHPDoc in `/** */` comments.
    static let phpInjections = #"""
        ((comment) @injection.content
          (#match? @injection.content "^/\\*\\*[^/]")
          (#set! injection.language "phpdoc"))
        """#
}
