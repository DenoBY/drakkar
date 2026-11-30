import Foundation
import Testing

@testable import DrakkarCore

/// PHP, HTML and CSS coloured as in Darcula.
@Suite struct PHPWebHighlightTests {
    /// Token texts with their roles, and the styles a query added to the role's own after a dot.
    private func spans(_ text: String, _ path: String) throws -> [String] {
        let language = try #require(SyntaxLanguage.forPath(path))
        let source = text as NSString
        return SyntaxHighlighter.tokens(in: text, language: language).map { token in
            let added = token.style.subtracting(token.role.style)
            let styles = [(SyntaxStyle.italic, ".italic"), (.bold, ".bold"), (.underline, ".underline")]
                .filter { added.contains($0.0) }.map(\.1).joined()
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            return "\(token.role)\(styles):\(source.substring(with: range))"
        }
    }

    @Test("PHP: tags, variables and fields, constants and static members in italic, calls, attributes, named arguments")
    func php() throws {
        let code = """
            <?php
            #[Pure]
            public static function serviceClass($shopOrType): string
            {
                $type = Shop::TYPE_SHOPIFY;
                if (is_null($type)) echo "Done\\n";
                return self::resolve(type: $type, strict: true);
            }
            """
        #expect(
            try spans(code, "JobUtils.php") == [
                "keyword:<?php", "metadata:#[Pure]",
                "keyword:public", "keyword:static", "keyword:function", "function:serviceClass",
                "variable:$shopOrType", "keyword:string",
                "variable:$type", "variable.italic:TYPE_SHOPIFY", "keyword:;",
                "keyword:if", "function:is_null", "variable:$type", "keyword:echo", "string:\"Done", "keyword:\\n",
                "string:\"", "keyword:;",
                "keyword:return", "keyword:self", "function.italic:resolve", "namedArgument:type", "variable:$type",
                "keyword:,", "namedArgument:strict", "keyword:true", "keyword:;",
            ]
        )
    }

    @Test("PHP: fields, static fields, constants, enum cases, methods and nullsafe calls")
    func phpMembers() throws {
        let code = """
            <?php
            class C { const A = B; public static $s; public $p; }
            enum E { case Active; }
            $o->p; $o?->q; $o->m(); $o?->n(); C::$s; C::class; \\App\\run(PHP_EOL, X);
            """
        #expect(
            try spans(code, "c.php") == [
                "keyword:<?php",
                "keyword:class", "keyword:const", "variable.italic:A", "variable.italic:B", "keyword:;",
                "keyword:public", "keyword:static", "variable.italic:$s", "keyword:;", "keyword:public", "variable:$p",
                "keyword:;",
                "keyword:enum", "keyword:case", "variable.italic:Active", "keyword:;",
                "variable:$o", "variable:p", "keyword:;", "variable:$o", "variable:q", "keyword:;",
                "variable:$o", "function:m", "keyword:;", "variable:$o", "function:n", "keyword:;",
                "variable.italic:$s", "keyword:;", "keyword:class;", "function:run", "variable.italic:PHP_EOL",
                "keyword:,", "variable.italic:X", "keyword:;",
            ]
        )
    }

    @Test("PHP: magic is only a method or function name; `$__x` is a variable, `$$x` a keyword `$`")
    func phpMagic() throws {
        let code = "<?php function __autoload() { parent::__construct(); $this->__get(); $__x; $$x; }"
        #expect(
            try spans(code, "m.php") == [
                "keyword:<?php", "keyword:function", "magic:__autoload", "keyword:parent", "magic:__construct",
                "keyword:;",
                "selfReference:$this", "magic:__get", "keyword:;", "variable:$__x", "keyword:;", "keyword:$",
                "variable:$x", "keyword:;",
            ]
        )
    }

    @Test("PHP: `<?=` and `?>` are keywords; escapes in both kinds of string; interpolated fields are variables")
    func phpTagsAndStrings() throws {
        let code = "<p><?= $x ?></p><?php echo 'a\\'b', \"x\\t{$o->p}\"; ?>"
        #expect(
            try spans(code, "t.php") == [
                "markupTag:<p>", "keyword:<?=", "variable:$x", "keyword:?>", "markupTag:</p>",
                "keyword:<?php", "keyword:echo", "string:'a", "keyword:\\'", "string:b'", "keyword:,",
                "string:\"x", "keyword:\\t", "string:{", "variable:$o", "variable:p", "string:}\"", "keyword:;",
                "keyword:?>",
            ]
        )
    }

    @Test("PHP: attribute brackets and names are metadata, their arguments keep their colours")
    func phpAttributes() throws {
        let code = "<?php\n#[Pure, Route('/a', name: 'x')]\nfunction f() {}"
        #expect(
            try spans(code, "a.php") == [
                "keyword:<?php", "metadata:#[Pure", "keyword:,", "metadata:Route", "string:'/a'", "keyword:,",
                "namedArgument:name", "string:'x'", "metadata:]", "keyword:function", "function:f",
            ]
        )
    }

    @Test("HTML: tags with their brackets, attributes, values, entities")
    func html() throws {
        let code = "<!DOCTYPE html><a href=\"/docs\" class=btn>Docs &amp; help</a><br/>"
        #expect(
            try spans(code, "index.html") == [
                "markupTag:<!DOCTYPE html><a", "markupAttribute:href", "markupValue:\"/docs\"",
                "markupAttribute:class", "markupValue:btn", "markupTag:>", "entity:&amp;", "markupTag:</a><br/>",
            ]
        )
    }

    @Test("CSS: selectors and functions as tags, properties, values and units, !important bold, url as a link")
    func css() throws {
        let code = """
            .btn:hover, a::before { color: #fff !important; margin: calc(4px + 1em); background: url(a.png); }
            @media (max-width: 600px) { [type="x"] { display: block; } }
            """
        #expect(
            try spans(code, "a.css") == [
                "markupTag:.btn:hover", "keyword:,", "markupTag:a::before",
                "markupAttribute:color", "markupValue:#fff", "keyword.bold:!important", "keyword:;",
                "markupAttribute:margin", "markupTag:calc", "number:4", "markupValue:px", "number:1", "markupValue:em",
                "keyword:;", "markupAttribute:background", "markupTag:url", "hyperlink:a.png", "keyword:;",
                "keyword:@media", "markupAttribute:max-width", "number:600", "markupValue:px",
                "markupAttribute:type", "string:\"x\"", "markupAttribute:display", "markupValue:block", "keyword:;",
            ]
        )
    }
}
