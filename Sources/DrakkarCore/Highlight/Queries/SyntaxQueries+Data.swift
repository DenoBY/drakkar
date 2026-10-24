extension SyntaxQueries {
    static let json = #"""
        [(true) (false) (null)] @keyword
        (number) @number
        (comment) @comment
        (string) @string
        """#

    static let yaml = #"""
        [(boolean_scalar) (null_scalar)] @keyword
        [(integer_scalar) (float_scalar)] @number
        (comment) @comment
        [(double_quote_scalar) (single_quote_scalar) (block_scalar)] @string
        """#

    static let toml = #"""
        (boolean) @keyword
        [(integer) (float) (offset_date_time) (local_date_time) (local_date) (local_time)] @number
        (comment) @comment
        (string) @string
        """#
}
