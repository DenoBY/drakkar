extension SyntaxQueries {
    // Keys and `$VAR` references are keywords, as in a `.env` file; a stage name after `AS` is the
    // name the instruction defines. A heredoc is a string unless it is the script of a `RUN`.
    static let dockerfile = #"""
        [
          "FROM" "AS" "RUN" "CMD" "LABEL" "EXPOSE" "ENV" "ADD" "COPY" "ENTRYPOINT" "VOLUME" "USER" "WORKDIR" "ARG"
          "ONBUILD" "STOPSIGNAL" "HEALTHCHECK" "SHELL" "MAINTAINER" "CROSS_BUILD" "NONE"
        ] @keyword
        [(heredoc_marker) (heredoc_end)] @keyword
        (arg_instruction name: (unquoted_string) @keyword)
        (env_pair name: (unquoted_string) @keyword)
        (label_pair key: (unquoted_string) @keyword)
        (expansion) @keyword

        (image_alias) @function
        [(param) (mount_param)] @parameter

        (expose_port) @number
        (comment) @comment
        [(double_quoted_string) (single_quoted_string) (json_string)] @string
        (escape_sequence) @keyword
        (copy_instruction (heredoc_block (heredoc_line) @string))
        (add_instruction (heredoc_block (heredoc_line) @string))
        (run_instruction
          (shell_command) @_command
          (heredoc_block (heredoc_line) @string)
          (#not-match? @_command "^<<"))
        """#

    /// Shell commands as shell code, and the heredoc a `RUN <<EOF` runs.
    static let dockerfileInjections = #"""
        ((shell_command) @injection.content
          (#not-match? @injection.content "^<<")
          (#set! injection.language "shell")
          (#set! injection.include-children "true"))
        ((run_instruction
          (shell_command) @_command
          (heredoc_block) @injection.content)
          (#match? @_command "^<<")
          (#set! injection.language "shell")
          (#set! injection.include-children "true"))
        """#

    // Variable names and references are keywords, as in a `.env` file; a target is the name a rule
    // defines, unless it is a special target such as `.PHONY`.
    static let make = #"""
        [
          "define" "endef" "include" "sinclude" "-include" "vpath" "export" "unexport" "override" "undefine"
          "private" "ifeq" "ifneq" "ifdef" "ifndef" "else" "endif" "VPATH" ".RECIPEPREFIX"
        ] @keyword
        (function_call function: _ @keyword)
        (shell_function "shell" @keyword)
        (variable_assignment name: (word) @keyword)
        (shell_assignment name: (word) @keyword)
        (define_directive name: (word) @keyword)
        (export_directive variables: (list (word) @keyword))
        [(variable_reference) (substitution_reference) (automatic_variable)] @keyword

        (targets (word) @keyword (#match? @keyword "^\\.[A-Z_]+$"))
        (rule (targets (word) @function))

        (comment) @comment
        (string) @string
        """#

    /// Each recipe line as shell code, its continuation lines with it; Make's own `$(…)` stay Make's.
    static let makeInjections = #"""
        ((recipe_line (shell_text)+ @injection.content)
          (#set! injection.language "shell"))
        """#
}
