extension SyntaxQueries {
    static let json = #"""
        [(true) (false) (null)] @keyword
        (number) @number
        (comment) @comment
        (string) @string
        """#

    // A key is a keyword even when it reads as a number or a quoted string: `200:`, `"a b":`.
    static let yaml = #"""
        (block_mapping_pair
          key: (flow_node [(plain_scalar (_) @keyword) (double_quote_scalar) @keyword (single_quote_scalar) @keyword]))
        (flow_pair
          key: (flow_node [(plain_scalar (_) @keyword) (double_quote_scalar) @keyword (single_quote_scalar) @keyword]))
        [(anchor) (alias)] @keyword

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
