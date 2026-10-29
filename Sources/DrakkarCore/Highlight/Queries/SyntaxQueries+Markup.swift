extension SyntaxQueries {
    /// Tags with their brackets, attribute names and values, entities.
    static let html = #"""
        [(tag_name) (erroneous_end_tag_name) (doctype) "<" ">" "</" "/>"] @markup-tag
        (attribute_name) @markup-attr
        [(attribute_value) (quoted_attribute_value)] @markup-value
        (entity) @entity
        (comment) @comment
        """#

    static let htmlInjections = #"""
        ((script_element (raw_text) @injection.content) (#set! injection.language "javascript"))
        ((style_element (raw_text) @injection.content) (#set! injection.language "css"))
        """#

    /// Selectors and CSS functions as tags, properties as attributes, values and units as attribute
    /// values; `url(…)` as a link.
    static let css = #"""
        [
          "@media" "@import" "@charset" "@namespace" "@supports" "@keyframes" (at_keyword) "and" "or" "not" "only"
          (from) (to) ";" ","
        ] @keyword
        (important) @keyword.bold
        (escape_sequence) @keyword
        [(tag_name) (class_selector) (id_selector) (nesting_selector) (universal_selector)] @markup-tag
        (pseudo_class_selector [":" (class_name)] @markup-tag)
        (pseudo_element_selector ["::" (tag_name)] @markup-tag)
        (function_name) @markup-tag
        [(property_name) (feature_name)] @markup-attr
        (attribute_selector (attribute_name) @markup-attr)
        (call_expression (function_name) @_url (arguments (plain_value) @hyperlink) (#eq? @_url "url"))
        [(integer_value) (float_value)] @number
        [(unit) (color_value) (plain_value)] @markup-value
        [(comment) (js_comment)] @comment
        (string_value) @string
        """#

    /// Markers as keywords, the language of a code block as a constant, a quote as a string, a link's
    /// address as a static call — Darcula's colours for Markdown.
    static let markdown = #"""
        [(atx_heading) (setext_heading)] @keyword
        [
          (list_marker_plus) (list_marker_minus) (list_marker_star) (list_marker_dot) (list_marker_parenthesis)
          (block_quote_marker) (block_continuation) (fenced_code_block_delimiter)
        ] @keyword
        (info_string) @variable.italic
        (thematic_break) @comment
        (link_destination) @function.italic
        (link_title) @string
        (block_quote (paragraph) @string)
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
        (strong_emphasis) @text.bold
        (emphasis) @text.italic
        [(emphasis_delimiter) (code_span_delimiter)] @keyword
        [
          (inline_link (link_text) @hyperlink)
          (full_reference_link (link_text) @hyperlink)
          (collapsed_reference_link (link_text) @hyperlink)
        ]
        [(uri_autolink) (email_autolink)] @hyperlink
        (link_destination) @function.italic
        (link_title) @string
        """#
}
