import Foundation

/// How a language's grammar writes the members ``ProjectUsage`` checks.
///
/// The node types of declarations, types, supertypes, attributes and contracts, and what makes a
/// member visible outside its file. Only the grammar's own vocabulary is here, never a framework's.
struct MemberSyntax: Sendable {
    /// What makes a member visible to the rest of the project.
    enum Visibility: Sendable {
        /// Every member.
        case always
        /// Every member but those with one of these words before the name.
        case unlessMarked(Set<String>)
        /// Only members with one of these words before the name.
        case whenMarked(Set<String>)
        /// Names that start with a capital letter.
        case exported
        /// The section of the type a member stands in, as C++'s `public:` and Ruby's `private`.
        case sections(Sections)
    }

    /// How sections of a type's body set the visibility of the members after them.
    struct Sections: Sendable {
        /// Nodes that open a section; their text is the section's word.
        var markers: Set<String>
        var shown: Set<String>
        var hidden: Set<String>
        /// Types whose members are hidden before any section, as a C++ `class`.
        var hiddenByDefault: Set<String> = []
        /// Declarations the sections apply to; empty for every one.
        var members: Set<String> = []
        /// Calls that hide the members they name, as Ruby's `private :run`.
        var hidingCalls: Set<String> = []
        /// The names of those calls.
        var hidingCallNames: Set<String> = []
    }

    /// How the language's test runner finds what it calls by name in test files, which no code of
    /// the project calls.
    struct TestRunner: Sendable {
        /// Starts of the names of test files: `test_` for `test_jobs.py`.
        var filePrefixes: [String] = []
        /// Ends of the names of test files: `_test.go`.
        var fileSuffixes: [String]
        /// Files whose every declaration the runner reaches by name, as pytest's fixtures in `conftest.py`.
        var runnerFiles: Set<String> = []
        /// Starts of the names of the functions and methods it runs: Go's `Test`, `Benchmark`.
        var functionPrefixes: [String]
        /// Starts of the names of the types whose members it runs, setup and teardown among them.
        var typePrefixes: [String] = []
    }

    /// Nodes that declare a member; the walk up from a symbol's name stops at the first.
    var declarations: Set<String>
    /// Nodes around a declaration that still belong to it, as a decorated definition.
    var wrappers: Set<String> = []
    /// Nodes that declare a type holding members.
    var types: Set<String>
    /// Children of a type that name its supertypes.
    var heritage: Set<String> = []
    /// Nodes of attributes, annotations and decorators.
    var attributes: Set<String> = []
    /// Types whose members others implement: interfaces, protocols, traits.
    var contracts: Set<String> = []
    /// Words before the name that leave a member for others to implement.
    var contractWords: Set<String> = ["abstract"]
    /// Nodes after the name that say the member overrides one, with the word `override`.
    var overrideMarkers: Set<String> = []
    /// Declarations of constructors and destructors the server may list as methods.
    var constructors: Set<String> = []
    /// Names of methods the language calls to build an object, as Ruby's `initialize`.
    var constructorNames: Set<String> = []
    /// Names of functions the language's runtime calls by itself, as C's `main`.
    var runtimeNames: Set<String> = []
    /// Blocks that implement a trait for a type when they have a `trait` field.
    var traitImplementations: Set<String> = []
    var visibility: Visibility
    /// Words before the name that keep a declaration outside any type to its file, as C's `static`.
    var fileWords: Set<String> = []
    /// Scopes that keep their declarations to the file when they have no name, as an anonymous namespace.
    var fileScopes: Set<String> = []
    /// Nodes around a name that define a member declared elsewhere, as C++'s `Job::run`.
    var definedElsewhere: Set<String> = []
    /// Words before the name that make a variable or a property a constant.
    var constantWords: Set<String> = []
    /// Nodes around a name that make it a field of a table, as Lua's `M.run`.
    var fieldAccess: Set<String> = []
    /// Kinds checked outside any type.
    var moduleMembers: Set<MemberDeclaration.Kind> = []
    /// True when the server lists a type's fields as variables, as pyright does.
    var typeVariablesAreMembers = false
    /// True when a type meets an interface without naming it, as in Go.
    var implicitInterfaces = false
    var tests: TestRunner?

    static func of(_ language: SyntaxLanguage) -> MemberSyntax? {
        byLanguage[language.name]
    }

    private static let byLanguage: [String: MemberSyntax] = [
        "php": php, "python": python, "go": go, "javascript": script, "typescript": script, "tsx": script,
        "rust": rust, "java": java, "kotlin": kotlin, "csharp": csharp, "swift": swift, "c": c, "cpp": cpp,
        "ruby": ruby, "lua": lua,
    ]

    static let php = MemberSyntax(
        declarations: [
            "method_declaration", "const_declaration", "property_declaration", "property_promotion_parameter",
        ],
        types: ["class_declaration", "interface_declaration", "trait_declaration", "enum_declaration"],
        heritage: ["base_clause", "class_interface_clause"],
        attributes: ["attribute_list"],
        contracts: ["interface_declaration"],
        visibility: .unlessMarked(["private"])
    )

    static let python = MemberSyntax(
        declarations: ["function_definition", "assignment"],
        wrappers: ["decorated_definition"],
        types: ["class_definition"],
        heritage: ["argument_list"],
        attributes: ["decorator"],
        visibility: .always,
        moduleMembers: [.function],
        typeVariablesAreMembers: true,
        tests: TestRunner(
            filePrefixes: ["test_"],
            fileSuffixes: ["_test.py"],
            runnerFiles: ["conftest.py"],
            functionPrefixes: ["test"],
            typePrefixes: ["Test"]
        )
    )

    static let go = MemberSyntax(
        declarations: [
            "function_declaration", "method_declaration", "const_spec", "field_declaration", "method_elem",
            "method_spec",
        ],
        types: ["type_spec"],
        contracts: ["interface_type"],
        visibility: .exported,
        moduleMembers: [.function, .method, .constant],
        implicitInterfaces: true,
        tests: TestRunner(fileSuffixes: ["_test.go"], functionPrefixes: ["Test", "Benchmark", "Example", "Fuzz"])
    )

    static let script = MemberSyntax(
        declarations: [
            "method_definition", "public_field_definition", "field_definition", "method_signature",
            "abstract_method_signature", "property_signature",
        ],
        types: ["class_declaration", "abstract_class_declaration", "class", "interface_declaration"],
        heritage: ["class_heritage"],
        attributes: ["decorator"],
        contracts: ["interface_declaration"],
        visibility: .unlessMarked(["private"])
    )

    static let rust = MemberSyntax(
        declarations: ["function_item", "const_item", "field_declaration", "function_signature_item"],
        types: ["impl_item", "struct_item", "trait_item", "enum_item"],
        attributes: ["attribute_item"],
        contracts: ["trait_item"],
        traitImplementations: ["impl_item"],
        visibility: .whenMarked(["pub"])
    )

    static let java = MemberSyntax(
        declarations: ["method_declaration", "field_declaration", "constructor_declaration", "constant_declaration"],
        types: ["class_declaration", "interface_declaration", "enum_declaration", "record_declaration"],
        heritage: ["superclass", "super_interfaces"],
        attributes: ["marker_annotation", "annotation"],
        contracts: ["interface_declaration", "annotation_type_declaration"],
        constructors: ["constructor_declaration"],
        visibility: .unlessMarked(["private"])
    )

    static let kotlin = MemberSyntax(
        declarations: ["function_declaration", "property_declaration", "secondary_constructor"],
        types: ["class_declaration", "object_declaration", "companion_object"],
        heritage: ["delegation_specifier"],
        attributes: ["annotation"],
        constructors: ["secondary_constructor"],
        visibility: .unlessMarked(["private"])
    )

    static let csharp = MemberSyntax(
        declarations: [
            "method_declaration", "field_declaration", "property_declaration", "constructor_declaration",
            "destructor_declaration", "event_declaration",
        ],
        types: ["class_declaration", "struct_declaration", "interface_declaration", "record_declaration"],
        heritage: ["base_list"],
        attributes: ["attribute_list"],
        contracts: ["interface_declaration"],
        constructors: ["constructor_declaration", "destructor_declaration"],
        visibility: .whenMarked(["public", "protected", "internal"])
    )

    static let swift = MemberSyntax(
        declarations: [
            "function_declaration", "property_declaration", "init_declaration", "deinit_declaration",
            "protocol_function_declaration", "protocol_property_declaration",
        ],
        types: ["class_declaration", "protocol_declaration"],
        heritage: ["inheritance_specifier"],
        attributes: ["attribute"],
        contracts: ["protocol_declaration"],
        constructors: ["init_declaration", "deinit_declaration"],
        visibility: .unlessMarked(["private", "fileprivate"])
    )

    /// Functions and global variables; a struct's fields are not members of an API.
    static let c = MemberSyntax(
        declarations: ["function_definition", "declaration"],
        types: ["struct_specifier", "union_specifier", "enum_specifier"],
        runtimeNames: ["main"],
        visibility: .always,
        fileWords: ["static"],
        constantWords: ["const"],
        moduleMembers: [.function, .variable, .constant]
    )

    /// Members of the public and protected sections, free functions and global constants.
    static let cpp = MemberSyntax(
        declarations: ["function_definition", "declaration", "field_declaration"],
        wrappers: ["template_declaration"],
        types: ["class_specifier", "struct_specifier", "union_specifier"],
        heritage: ["base_class_clause"],
        attributes: ["attribute_declaration"],
        contractWords: ["virtual"],
        overrideMarkers: ["virtual_specifier"],
        runtimeNames: ["main"],
        visibility: .sections(
            Sections(
                markers: ["access_specifier"],
                shown: ["public", "protected"],
                hidden: ["private"],
                hiddenByDefault: ["class_specifier"]
            )
        ),
        fileWords: ["static"],
        fileScopes: ["namespace_definition"],
        definedElsewhere: ["qualified_identifier"],
        constantWords: ["const", "constexpr"],
        moduleMembers: [.function, .constant]
    )

    /// Methods before `private` or `protected` and not named by `private :x`, and constants.
    static let ruby = MemberSyntax(
        declarations: ["method", "singleton_method", "assignment"],
        wrappers: ["argument_list", "call"],
        types: ["class", "module", "singleton_class"],
        heritage: ["superclass"],
        constructorNames: ["initialize"],
        visibility: .sections(
            Sections(
                markers: ["identifier"],
                shown: ["public"],
                hidden: ["private", "protected"],
                members: ["method"],
                hidingCalls: ["call"],
                hidingCallNames: ["private", "protected", "private_constant", "private_class_method"]
            )
        ),
        moduleMembers: [.constant]
    )

    /// Global functions and the fields of tables, as a module's `function M.run`; `local` ones are not.
    static let lua = MemberSyntax(
        declarations: ["function_declaration", "assignment_statement"],
        wrappers: ["variable_declaration"],
        types: [],
        visibility: .unlessMarked(["local"]),
        fieldAccess: ["dot_index_expression", "method_index_expression"],
        moduleMembers: [.function, .method, .property, .constant]
    )
}
