extension SyntaxQueries {
    /// Tags as keywords, attribute names as parameters, their values as strings.
    static let html = #"""
        [(tag_name) (erroneous_end_tag_name) (doctype)] @keyword
        (attribute_name) @parameter
        [(attribute_value) (quoted_attribute_value)] @string
        (comment) @comment
        """#

    static let htmlInjections = #"""
        ((script_element (raw_text) @injection.content) (#set! injection.language "javascript"))
        ((style_element (raw_text) @injection.content) (#set! injection.language "css"))
        """#

    /// Selectors as the names a rule defines, properties as parameters, at-rules as keywords.
    static let css = #"""
        [
          "@media" "@import" "@charset" "@namespace" "@supports" "@keyframes" (at_keyword) (important) "and" "or"
          "not" "only" (from) (to)
        ] @keyword
        [(tag_name) (class_selector) (id_selector) (nesting_selector) (universal_selector)] @function
        (pseudo_class_selector (class_name) @function)
        (pseudo_element_selector (tag_name) @function)
        (property_name) @parameter
        (feature_name) @parameter
        [(integer_value) (float_value) (color_value)] @number
        (comment) @comment
        (string_value) @string
        """#

    static let markdown = #"""
        [(atx_heading) (setext_heading)] @keyword
        [
          (list_marker_plus) (list_marker_minus) (list_marker_star) (list_marker_dot) (list_marker_parenthesis)
          (block_quote_marker) (block_continuation)
        ] @keyword
        [(fenced_code_block_delimiter) (info_string) (thematic_break)] @comment
        [(link_destination) (link_title)] @string
        """#

    /// Fenced code in the language its info string names, HTML blocks, and the inline grammar for
    /// paragraph text — each block on its own, so an edit re-parses only the blocks it touches.
    static let markdownInjections = #"""
        (fenced_code_block
          (info_string (language) @injection.language)
          (code_fence_content) @injection.content)
        ((html_block) @injection.content (#set! injection.language "html"))
        ((inline) @injection.content (#set! injection.language "markdown_inline"))
        """#

    static let markdownInline = #"""
        (code_span) @string
        [(link_destination) (link_title) (uri_autolink) (email_autolink)] @string
        [(emphasis_delimiter) (code_span_delimiter)] @comment
        """#
}
