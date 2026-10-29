extension SyntaxQueries {
    /// PHPDoc colours inside the doc comment's italic: tags, types in the text's colour,
    /// `$names` as variables, the method of `@method`, template names.
    ///
    /// The grammar wraps a block it cannot read whole in an error, so the patterns ask for little
    /// structure. A type named `T` or `TKey` counts as a template wherever it stands, since the grammar cannot resolve
    /// `@template`, a query cannot.
    static let phpdoc = #"""
        (tag_name) @doc-tag
        ((tag (tag_name) @_tag . (named_type) @doc-template) (#match? @_tag "template"))
        ((named_type (name) @doc-template) (#match? @doc-template "^T([A-Z][A-Za-z0-9]*)?$"))
        ((tag (tag_name) @_tag (name) @function) (#match? @_tag "method$"))
        [
          (named_type) (primitive_type) (union_type) (intersection_type) (array_type) (generic_type)
          (optional_type) (disjunctive_normal_form_type) (static)
        ] @text
        (variable_name) @variable
        """#

    /// JSDoc: tags, and the `{type}` after one as its value.
    static let jsdoc = #"""
        (tag_name) @doc-tag
        (tag ["{" "}"] @doc-tag-value)
        (tag (type) @doc-tag-value)
        """#

    /// Javadoc: tags, inline ones too, a parameter's name as the tag's value, and the HTML of the text.
    static let javadoc = #"""
        (tag_name) @doc-tag
        (param_tag parameter_name: (_) @doc-tag-value)
        """#

    /// The HTML in a Javadoc text, only where it has a tag.
    static let javadocInjections = #"""
        ((description) @injection.content
          (#match? @injection.content "<[A-Za-z/]")
          (#set! injection.language "doc_html"))
        """#

    /// HTML tags inside a doc comment, attributes and all, in the doc markup colour.
    static let docHTML = #"""
        [(start_tag) (end_tag) (self_closing_tag) (erroneous_end_tag)] @doc-markup
        """#
}
