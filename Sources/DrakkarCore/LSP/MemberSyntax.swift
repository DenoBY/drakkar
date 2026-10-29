import Foundation

/// How a language's grammar writes the members ``ProjectUsage`` checks: the node types of
/// declarations, types, supertypes, attributes and contracts, and what makes a member visible
/// outside its file.
///
/// Only the grammar's own vocabulary is here, never a framework's.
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
    /// Declarations of constructors and destructors the server may list as methods.
    var constructors: Set<String> = []
    /// Blocks that implement a trait for a type when they have a `trait` field.
    var traitImplementations: Set<String> = []
    var visibility: Visibility
    /// Kinds checked outside any type.
    var moduleMembers: Set<MemberDeclaration.Kind> = []
    /// True when the server lists a type's fields as variables, as pyright does.
    var typeVariablesAreMembers = false
    /// True when a type meets an interface without naming it, as in Go.
    var implicitInterfaces = false

    static func of(_ language: SyntaxLanguage) -> MemberSyntax? {
        switch language.name {
        case "php": php
        case "python": python
        case "go": go
        case "javascript", "typescript", "tsx": script
        case "rust": rust
        case "java": java
        case "kotlin": kotlin
        case "csharp": csharp
        case "swift": swift
        default: nil
        }
    }

    static let php = MemberSyntax(
        declarations: ["method_declaration", "const_declaration", "property_declaration", "property_promotion_parameter"],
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
        typeVariablesAreMembers: true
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
        implicitInterfaces: true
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
}
