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

    // A .env line is `KEY=value` read by the bash grammar: the whole value is a string however the
    // shell would split it — unquoted, quoted, a number, or words after a space — and a `$VAR` or
    // `${VAR}` in it is a keyword, as the key it names.
    static let dotenv = #"""
        "export" @keyword
        (variable_assignment name: (variable_name) @keyword)
        (declaration_command (variable_name) @keyword)
        (variable_assignment value: (_) @string)
        (command (variable_assignment) name: (command_name) @string)
        (command (variable_assignment) argument: (_) @string)
        [(simple_expansion) (expansion)] @keyword
        (comment) @comment
        """#
}
