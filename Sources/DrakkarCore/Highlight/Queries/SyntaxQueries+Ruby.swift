extension SyntaxQueries {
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
            "protected" "public"))

        (method name: (_) @function)
        (singleton_method name: (_) @function)

        [(integer) (float) (rational) (complex)] @number
        (comment) @comment
        [
          (string) (character) (subshell) (string_array) (symbol_array) (regex) (heredoc_beginning)
          (heredoc_body)
        ] @string
        (interpolation) @plain
        """#
}
