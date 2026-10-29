extension SyntaxQueries {
    /// Keys as properties, `:` and `,` as keywords, the way Darcula colours JSON.
    static let json = #"""
        (pair key: (string) @variable)
        [(true) (false) (null)] @keyword
        [":" ","] @keyword
        (number) @number
        (comment) @comment
        (string) @string
        (escape_sequence) @keyword
        """#

    // A key is a keyword even when it reads as a number or a quoted string: `200:`, `"a b":`. Comments
    // are in the doc-comment colour, as in Darcula.
    static let yaml = #"""
        (block_mapping_pair
          key: (flow_node [(plain_scalar (_) @keyword) (double_quote_scalar) @keyword (single_quote_scalar) @keyword]))
        (flow_pair
          key: (flow_node [(plain_scalar (_) @keyword) (double_quote_scalar) @keyword (single_quote_scalar) @keyword]))
        [(anchor) (alias)] @markup-tag

        [(boolean_scalar) (null_scalar)] @keyword
        [(integer_scalar) (float_scalar)] @number
        (comment) @doc-comment
        [(double_quote_scalar) (single_quote_scalar) (block_scalar)] @string
        """#

    static let toml = #"""
        (boolean) @keyword
        [(integer) (float) (offset_date_time) (local_date_time) (local_date) (local_time)] @number
        (comment) @comment
        (string) @string
        """#
}
