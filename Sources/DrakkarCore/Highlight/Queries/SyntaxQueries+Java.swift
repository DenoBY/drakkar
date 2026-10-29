extension SyntaxQueries {
    /// Colours for Java: Javadoc, annotations, fields, static ones and constants in
    /// italic, a static call in italic in the text's colour, `;` `,` and escapes as keywords.
    ///
    /// Without scopes a capitalised object stands for a class (`Repo.find()`, `User.MAX`) and a name in
    /// capitals for a constant.
    static let java = #"""
        (this) @self

        [
          "abstract" "assert" "break" "byte" "case" "catch" "char" "class" "continue" "default" "do" "double"
          "else" "enum" "extends" "final" "finally" "float" "for" "if" "implements" "import" "instanceof" "int"
          "interface" "long" "native" "new" "package" "permits" "private" "protected" "public" "record" "return"
          "sealed" "short" "static" "strictfp" "switch" "synchronized" "throw" "throws" "transient" "try"
          "volatile" "while" "yield" "module" "open" "requires" "transitive" "exports" "opens" "to" "uses"
          "provides" "with" "non-sealed" "when"
        ] @keyword
        [(true) (false) (null_literal) (super) (void_type) (integral_type) (floating_point_type) (boolean_type)]
          @keyword
        ((type_identifier) @keyword (#eq? @keyword "var"))
        [";" ","] @keyword

        (marker_annotation "@" @metadata name: (_) @metadata)
        (annotation "@" @metadata name: (_) @metadata)

        (method_declaration name: (identifier) @function)
        (constructor_declaration name: (identifier) @function)
        ((method_invocation object: (identifier) @_class name: (identifier) @text.italic)
          (#match? @_class "^[A-Z]"))

        (field_declaration
          (modifiers "static") declarator: (variable_declarator name: (identifier) @variable.italic))
        (field_declaration declarator: (variable_declarator name: (identifier) @variable))
        (constant_declaration declarator: (variable_declarator name: (identifier) @variable.italic))
        (enum_constant name: (identifier) @variable.italic)
        ((field_access object: (identifier) @_class field: (identifier) @variable.italic)
          (#match? @_class "^[A-Z]"))
        (field_access field: (identifier) @variable)
        ((identifier) @variable.italic (#match? @variable.italic "^[A-Z][A-Z0-9_]+$"))

        [
          (decimal_integer_literal) (hex_integer_literal) (octal_integer_literal) (binary_integer_literal)
          (decimal_floating_point_literal) (hex_floating_point_literal)
        ] @number
        ((block_comment) @doc-comment (#match? @doc-comment "^/\\*\\*[^/]"))
        [(line_comment) (block_comment)] @comment
        [(string_literal) (character_literal)] @string
        (escape_sequence) @keyword
        (string_interpolation) @plain
        """#

    /// Javadoc in `/** */` comments.
    static let javaInjections = #"""
        ((block_comment) @injection.content
          (#match? @injection.content "^/\\*\\*[^/]")
          (#set! injection.language "javadoc"))
        """#

    /// Colours for Kotlin: KDoc, annotations, properties, constants in italic,
    /// escapes as keywords; calls keep the text's colour.
    ///
    /// A local or top-level `val` is no property here.
    /// The grammar keeps a string's escapes inside its text, so only a character's escape is coloured.
    static let kotlin = #"""
        (this_expression) @self

        [
          "abstract" "annotation" "as" "break" "catch" "class" "companion" "constructor" "continue" "crossinline"
          "do" "else" "enum" "expect" "external" "final" "finally" "for" "fun" "if" "import" "in" "infix" "init"
          "inline" "inner" "interface" "internal" "is" "lateinit" "noinline" "null" "object" "open" "operator"
          "out" "override" "package" "private" "protected" "public" "return" "sealed" "super" "suspend" "tailrec"
          "throw" "try" "typealias" "val" "var" "vararg" "when" "where" "while" "actual" "data" "by" "get" "set"
        ] @keyword
        [(boolean_literal) (property_modifier) (reification_modifier)] @keyword
        ((jump_expression) @keyword (#match? @keyword "^(break|continue)@"))
        (jump_expression (label) @plain)
        ((type_identifier) @keyword
          (#any-of? @keyword "Int" "Long" "Short" "Byte" "Double" "Float" "Boolean" "Char" "String" "Unit" "Any"
            "Nothing"))

        (annotation "@" @metadata)
        (annotation (user_type) @metadata)
        (annotation (constructor_invocation (user_type) @metadata))
        (annotation (use_site_target) @metadata)
        (file_annotation ["@" "file" ":"] @metadata)
        (file_annotation (user_type) @metadata)
        (file_annotation (constructor_invocation (user_type) @metadata))

        (function_declaration (simple_identifier) @function)
        (value_argument (simple_identifier) @parameter "=")

        (property_declaration
          (modifiers (property_modifier)) (variable_declaration (simple_identifier) @variable.italic))
        (class_body (property_declaration (variable_declaration (simple_identifier) @variable)))
        (class_parameter (binding_pattern_kind) (simple_identifier) @variable)
        (call_expression (navigation_expression (navigation_suffix (simple_identifier) @plain)))
        ((navigation_suffix (simple_identifier) @variable.italic) (#match? @variable.italic "^[A-Z][A-Z0-9_]+$"))
        ((navigation_suffix (simple_identifier) @variable) (#match? @variable "^[a-z_]"))

        [
          (integer_literal) (hex_literal) (bin_literal) (real_literal) (long_literal) (unsigned_literal)
        ] @number
        (shebang_line) @comment
        ((multiline_comment) @doc-comment (#match? @doc-comment "^/\\*\\*[^/]"))
        [(line_comment) (multiline_comment)] @comment
        [(string_literal) (character_literal)] @string
        (character_escape_seq) @keyword
        [(interpolated_expression) (interpolated_identifier)] @plain
        """#
}
