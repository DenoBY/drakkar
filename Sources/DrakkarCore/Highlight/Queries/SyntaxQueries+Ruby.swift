extension SyntaxQueries {
    /// Colours for Ruby.
    ///
    /// Instance, class and global variables, constants in italic, escapes as keywords. Without scopes a name
    /// in capitals stands for a constant, a class name does not.
    static let ruby = #"""
        (self) @self

        [
          "alias" "and" "begin" "break" "case" "class" "def" "defined?" "do" "else" "elsif" "end" "ensure" "for"
          "if" "in" "module" "next" "not" "or" "redo" "rescue" "retry" "return" "then" "undef" "unless" "until"
          "when" "while" "yield" "BEGIN" "END"
        ] @keyword
        [(true) (false) (nil) (super)] @keyword
        ((identifier) @keyword
          (#any-of? @keyword "attr_reader" "attr_writer" "attr_accessor" "require" "require_relative" "private"
            "protected" "public" "__FILE__" "__LINE__" "__ENCODING__"))
        (hash_splat_nil "nil" @keyword)

        (method name: (_) @function)
        (singleton_method name: (_) @function)

        [(instance_variable) (class_variable) (global_variable)] @variable
        ((constant) @variable.italic (#match? @variable.italic "^[A-Z][A-Z0-9_]+$"))

        [(integer) (float) (rational) (complex)] @number
        (comment) @comment
        [
          (string) (character) (subshell) (string_array) (symbol_array) (regex) (heredoc_beginning)
          (heredoc_body)
        ] @string
        (escape_sequence) @keyword
        (interpolation) @plain
        """#
}
