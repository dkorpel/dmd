/**
Tests for `dmd -lsp` (Language Server Protocol).

Each test case spawns a fresh `dmd -lsp`, drives it through a scripted
client session, then asserts on the captured server output.

To add a case, append to `cases` below: give it a name, the D source
the server should see, a delegate that sends the requests, and a list
of substrings expected in the server's output.
*/
module test.dshell.lsp;

import dshell;

import std.algorithm : canFind, count, startsWith;
import std.array : appender, Appender, replace;
import std.conv : to;
import std.format : format;
import std.json : JSONValue;
import std.string : strip;

int main()
{
    int failed;
    foreach (ref c; cases)
    {
        try
        {
            runCase(c);
            writefln("LSP test passed: %s", c.name);
        }
        catch (Throwable t)
        {
            writefln("LSP test FAILED: %s\n%s", c.name, t.msg);
            failed++;
        }
    }

    try
    {
        runStress();
        writefln("LSP test passed: %s", "stress-memory");
    }
    catch (Throwable t)
    {
        writefln("LSP test FAILED: %s\n%s", "stress-memory", t.msg);
        failed++;
    }

    return failed == 0 ? 0 : 1;
}

// ----------------------------------------------------------------------------
// Test cases
// ----------------------------------------------------------------------------

enum reanalysisSource = "module recache;\nimport core.stdc.stdarg;\n"
    ~ "pragma(printf) extern(C) int myprintf(const(char)* fmt, va_list ap);\n"
    ~ "struct H { int x; size_t toHash() const nothrow @safe { return x; } }\n"
    ~ "void f()\n{\n    int[H] aa;\n    aa[H(1)] = 2;\n    int[4] x, y, z;\n    x[] = y[] + z[];\n"
    ~ "    if (!undefinedThing) {}\n}\n";

struct Case
{
    string name;
    string source;
    void delegate(ref LspClient) script;
    string[] expected;
    string[] absent;      // substrings that must not appear in the output
    string extraName;     // a second module written next to the source, importable by this name
    string extraSource;
}

immutable Case[] cases = [
    // textDocument/hover on a VarDeclaration shows the declaration in a D code block
    {
        name: "hover-vardecl",
        source: "module hover_test;\n\nint answer = 42;\n",
        script: (ref c) { c.hover(2, 4); },
        expected: [`"kind":"markdown"`, "```d\\nint answer = 42\\n```"],
    },
    // textDocument/hover on a FuncDeclaration
    {
        name: "hover-funcdecl",
        source: "module hover_func;\n\nvoid greet() {}\n",
        script: (ref c) { c.hover(2, 5); },
        expected: ["```d\\nvoid greet()\\n```"],
    },
    // A template function shows its declaration without the body, and the
    // ddoc comment follows the code block
    {
        name: "hover-template-ddoc",
        source: "module hover_tpl;\n\n/// Generic greeting\nvoid gen(T)(T val) { int body_; }\nvoid main() { gen(1); }\n",
        script: (ref c) { c.hover(3, 6); c.hover(4, 15); },
        expected: ["```d\\ngen(T)(T val)\\n```\\n\\nGeneric greeting"],
        absent: [`body_`],
    },
    // Hover on a use site shows the declaration, not just the type
    {
        name: "hover-use-site",
        source: "module hover_use;\n\nstruct S { int field; }\nvoid main() { S s; s.field = 1; }\n",
        script: (ref c) { c.hover(3, 21); c.hover(3, 14); },
        expected: ["```d\\nint field\\n```", "```d\\nstruct S\\n```"],
    },
    // textDocument/definition jumps from a use site to the declaration
    {
        name: "definition-funcall",
        source: "module def_test;\n\nint foo() { return 1; }\nvoid main() { foo(); }\n",
        script: (ref c) { c.definition(3, 14); },
        expected: [`"uri":"file://`, `"line":2`, `"character":4`],
    },
    // textDocument/definition on a member access jumps to the field declaration
    {
        name: "definition-field",
        source: "module def_field;\n\nstruct S { int field; }\nvoid main() { S s; s.field = 3; }\n",
        script: (ref c) { c.definition(3, 21); },
        expected: [`"uri":"file://`, `"line":2`, `"character":15`],
    },
    // textDocument/definition on a type name jumps to the type declaration
    {
        name: "definition-type",
        source: "module def_type;\n\nstruct Other { int x; }\nvoid main() { Other o; }\n",
        script: (ref c) { c.definition(3, 15); },
        expected: [`"uri":"file://`, `"line":2`, `"character":7`],
    },
    // Each part of a qualified type `A.B` resolves, also when it names an
    // expression (an enum member) rather than a type
    {
        name: "definition-qualified-type",
        source: "module def_qual;\n\nenum E { a, b }\nstruct S { struct In { int z; } }\nalias A = E.b;\nS.In g;\n",
        script: (ref c) { c.definition(4, 10); c.definition(4, 12); c.definition(5, 0); c.definition(5, 3); },
        expected: [`{"line":2,"character":5}`, `{"line":2,"character":12}`,
            `{"line":3,"character":7}`, `{"line":3,"character":18}`],
    },
    // The name of a parameter with a pointer type
    {
        name: "definition-pointer-param",
        source: "module def_ptr;\n\nstruct S { int field; }\nvoid f(S* p) { p.field = 1; auto q = &f; }\n",
        script: (ref c) { c.definition(3, 10); },
        expected: [`{"line":3,"character":10}`],
    },
    // A member access through a pointer
    {
        name: "definition-pointer-member",
        source: "module def_ptr;\n\nstruct S { int field; }\nvoid f(S* p) { p.field = 1; auto q = &f; }\n",
        script: (ref c) { c.definition(3, 17); },
        expected: [`{"line":2,"character":15}`],
    },
    // `&func`, folded into one expression at the `&`
    {
        name: "definition-address-of",
        source: "module def_ptr;\n\nstruct S { int field; }\nvoid f(S* p) { p.field = 1; auto q = &f; }\n",
        script: (ref c) { c.definition(3, 38); },
        expected: [`{"line":3,"character":5}`],
    },
    // A UFCS call of a template with explicit arguments
    {
        name: "definition-ufcs-template",
        source: "module def_ufcs;\n\nT twice(T)(T x) { return x; }\nint g(int i) { return i.twice!int; }\n",
        script: (ref c) { c.definition(3, 25); },
        expected: [`{"line":2,"character":2}`],
    },
    // A lambda's parameter declaration
    {
        name: "definition-lambda-param",
        source: "module def_lam;\n\nvoid f() { auto g = (int c) => c + 1; }\n",
        script: (ref c) { c.definition(2, 25); },
        expected: [`{"line":2,"character":25}`],
    },
    // Names in a template's body resolve through its instances
    {
        name: "definition-template-body",
        source: "module def_tbody;\n\nT twice(T)(T x) { return x; }\nint g() { return twice(1); }\n",
        script: (ref c) { c.definition(2, 25); },
        expected: [`{"line":2,"character":13}`],
    },
    // Template parameters, including an alias parameter called as a function
    {
        name: "definition-template-param",
        source: "module def_tparam;\n\nR first(R)(R r) { return r; }\nauto twice(alias fun)(int x) { return fun(fun(x)); }\n"
            ~ "int g() { return first(1) + twice!(a => a + 1)(2); }\n",
        script: (ref c) { c.definition(2, 11); c.definition(3, 42); c.references(2, 0); },
        expected: [`{"line":2,"character":8}`, `{"line":3,"character":17}`,
            `{"line":2,"character":0}`, `{"line":2,"character":8}`, `{"line":2,"character":11}`],
        absent: [`{"line":4,"character":17}`],
    },
    // A sequence variable is expanded into generated fields
    {
        name: "definition-sequence",
        source: "module def_seq;\nalias Seq(T...) = T;\nstruct C { Seq!(int, int) xs; int f() { return xs[0]; } }\n",
        script: (ref c) { c.definition(2, 47); },
        expected: [`{"line":2,"character":26}`],
    },
    // A name resolves even when the expression around it has errors
    {
        name: "definition-in-error-expression",
        source: "module def_err;\nint x;\nvoid f() { int y = x + q; }\n",
        script: (ref c) { c.definition(2, 19); },
        expected: [`{"line":1,"character":4}`],
    },
    {
        name: "definition-failed-template-instance",
        source: "module def_tifail;\nstruct S(U) if (is(U == int)) { U u; }\nS!string s;\n",
        script: (ref c) { c.definition(2, 0); },
        expected: [`{"line":1,"character":7}`],
    },
    {
        name: "definition-if-declaration",
        source: "module def_if;\nint* get() { return null; }\nvoid f() { if (auto p = get()) { *p = 1; } }\n",
        script: (ref c) { c.definition(2, 34); c.hover(2, 20); },
        expected: [`{"line":2,"character":20}`, "int* p = get()"],
    },
    // Hovering `auto`/`const`, `typeof` or `__traits` shows what it stands for
    {
        name: "hover-type-keywords",
        source: "module hov_kw;\nstruct S { int m; }\nvoid f()\n{\n    const x = 1.5;\n    typeof(x * 2) z;\n    alias M = __traits(getMember, S, \"m\");\n}\n",
        script: (ref c) { c.hover(4, 4); c.hover(5, 4); c.hover(6, 14); c.hover(4, 10); },
        expected: ["const(double)", "```d\\ndouble", "```d\\nm\\n", "```d\\nconst(double) x = 1.5"],
    },
    // An enum shows its base type, a member its value
    {
        name: "hover-enum",
        source: "module hov_enum;\nenum E {a, b}\nenum F : ubyte { f = 3 }\n",
        script: (ref c) { c.hover(1, 5); c.hover(2, 17); },
        expected: ["enum E : int", "F.f = 3\\n"],
    },
    // A use of a renamed selective import goes to what it imports
    {
        name: "definition-renamed-import",
        source: "module def_ren;\nimport def_ren_helper : two = helperTwo;\nint u = two;\n",
        script: (ref c) { c.definition(2, 8); },
        expected: [`def_ren_helper.d","range":{"start":{"line":1,"character":4}`],
        extraName: "def_ren_helper",
        extraSource: "module def_ren_helper;\nint helperTwo;\n",
    },
    // The module and the selected names of an import statement
    {
        name: "definition-import",
        source: "module def_imp;\n\nimport def_imp_helper : one,\n    two = helperTwo;\n",
        script: (ref c) { c.definition(2, 10); c.definition(2, 24); c.definition(3, 5); c.definition(3, 12); },
        expected: [`def_imp_helper.d","range":{"start":{"line":0,"character":0}`, `{"line":1,"character":4}`,
            `{"line":2,"character":4}`, `{"line":2,"character":4}`],
        extraName: "def_imp_helper",
        extraSource: "module def_imp_helper;\nint one;\nint helperTwo;\n",
    },
    // Hover on an alias of a symbol shows the qualified target
    {
        name: "hover-alias-qualified",
        source: "module hover_alias;\n\nenum E { a, b }\nalias A = E.b;\n",
        script: (ref c) { c.hover(3, 6); c.hover(3, 12); },
        expected: ["```d\\nalias A = hover_alias.E.b\\n```", "```d\\nE.b = 1\\n```"],
    },
    // Member completion after `s.` lists the struct's fields and methods,
    // even though `s.` at the end of a block is incomplete source
    {
        name: "completion-member",
        source: "module comp_test;\n\nstruct S { int field; void method() {} }\nvoid main() {\n    S s;\n    s.\n}\n",
        script: (ref c) { c.completion(5, 6); },
        expected: [`"label":"field","kind":5`, `"label":"method","kind":2`],
    },
    // Member completion also offers module-level functions callable via UFCS
    {
        name: "completion-ufcs",
        source: "module comp_ufcs;\n\nstruct V { int x; }\nint scaled(V v, int f) { return v.x * f; }\nint other(int i) { return i; }\nvoid main() {\n    V v;\n    v.\n}\n",
        script: (ref c) { c.completion(7, 6); },
        expected: [`"label":"x","kind":5`, `"label":"scaled","kind":3`],
    },
    // `this.` completes to the enclosing aggregate's members
    {
        name: "completion-this",
        source: "module comp_this;\n\nstruct S\n{\n    int field;\n    void m()\n    {\n        this.\n    }\n}\n",
        script: (ref c) { c.completion(7, 13); },
        expected: [`"label":"field","kind":5`, `"label":"m","kind":2`],
    },
    // A type name before the `.` completes to its members (enum members here)
    {
        name: "completion-enum-type",
        source: "module comp_enum;\n\nenum E { one, two }\nvoid main() {\n    E.\n}\n",
        script: (ref c) { c.completion(4, 6); },
        expected: [`"label":"one","kind":20`, `"label":"two","kind":20`],
    },
    // Types nested inside aggregates are found too
    {
        name: "completion-nested-enum",
        source: "module comp_nested;\n\nstruct S { enum E { one } }\nvoid main() {\n    S.E.\n}\n",
        script: (ref c) { c.completion(4, 8); },
        expected: [`"label":"one","kind":20`],
    },
    // Static members of a struct offered after the type name
    {
        name: "completion-type-static",
        source: "module comp_static;\n\nstruct M { enum one = 1; static int two() { return 2; } }\nvoid main() {\n    M.\n}\n",
        script: (ref c) { c.completion(4, 6); },
        expected: [`"label":"one"`, `"label":"two"`],
    },
    // A `.` after a non-identifier (like `]`) offers nothing rather than
    // falling back to module-level symbols
    {
        name: "completion-baredot",
        source: "module comp_baredot;\n\nvoid main() {\n    int[3] a;\n    a[0].\n}\n",
        script: (ref c) { c.completion(4, 9); },
        expected: [`"items":[]`],
    },
    // Completion without a leading `.` lists module-level types and functions
    {
        name: "completion-module-scope",
        source: "module comp_glob;\n\nstruct Point { int x; }\nenum Color { red }\nint area() { return 1; }\nvoid main() {\n    \n}\n",
        script: (ref c) { c.completion(6, 4); },
        expected: [`"label":"Point","kind":22`, `"label":"Color","kind":13`, `"label":"area","kind":3`],
    },
    // Scope completion offers parameters and the locals declared before the
    // cursor in enclosing blocks, but not locals declared after it
    {
        name: "completion-scope-locals",
        source: "module comp_locals;\n\nvoid main(string[] args)\n{\n    int localCounter = 3;\n    if (args.length)\n    {\n        int inner;\n        loc\n    }\n    int after;\n}\n",
        script: (ref c) { c.completion(8, 11); },
        expected: [`"label":"localCounter","kind":6`, `"label":"inner","kind":6`, `"label":"args","kind":6`, `"label":"main","kind":3`],
        absent: [`"label":"after"`],
    },
    // Names from an imported module are offered, except its private ones;
    // the import sees the file next to the source via -I
    {
        name: "completion-imports",
        source: "module comp_imp;\n\nimport comp_imp_helper;\nvoid main()\n{\n    hel\n}\n",
        script: (ref c) { c.completion(5, 7); },
        expected: [`"label":"helperFn","kind":3`],
        absent: [`"label":"hidden"`],
        extraName: "comp_imp_helper",
        extraSource: "module comp_imp_helper;\nint helperFn() { return 1; }\nprivate int hidden;\n",
    },
    // Members of the expression before the dot, whatever its shape
    {
        name: "completion-chain",
        source: "module comp_chain;\n\nstruct V { int x; V scaled(int f) { return this; } }\nV[] many() { return null; }\nint total(int[] a) { return 0; }\nvoid f1(V v)\n{\n    v.scaled(2).\n}\nvoid f2()\n{\n    many()[0].\n}\nvoid f3(int[] arr)\n{\n    arr.\n}\n",
        script: (ref c) { c.completion(7, 16); c.completion(11, 14); c.completion(15, 8); },
        expected: [`"label":"scaled","kind":2`, `"label":"x","kind":5`, `"label":"total","kind":3`],
    },
    // Completion on a partially typed member name still lists the members
    {
        name: "completion-partial-member",
        source: "module comp_partial;\n\nstruct V { int x; void scaled() {} }\nvoid main()\n{\n    V v;\n    v.sc\n}\n",
        script: (ref c) { c.completion(6, 8); },
        expected: [`"label":"scaled","kind":2`, `"label":"x","kind":5`],
    },
    // Items carry a detail, ddoc documentation and a deprecated tag
    {
        name: "completion-item-details",
        source: "module comp_detail;\n\n/// Adds numbers\nint add(int a, int b) { return a + b; }\ndeprecated void old() {}\nvoid main()\n{\n    ad\n}\n",
        script: (ref c) { c.completion(7, 6); },
        expected: [`"label":"add","kind":3,"sortText":"01add","detail":"int(int a, int b)","documentation":{"kind":"markdown","value":"Adds numbers\n"}`,
                   `"label":"old","kind":3,"sortText":"01old","detail":"void()","tags":[1]`],
    },
    // textDocument/semanticTokens/full classifies identifiers by what they
    // resolve to, as delta-encoded [line, column, length, type, modifiers] runs:
    // struct S (declaration), field f (declaration), function main
    // (declaration), S as a type, s (declaration), then s.f as uses
    {
        name: "semantic-tokens-identifiers",
        source: "module sem_id;\nstruct S { int f; }\nvoid main() { S s; s.f = 1; }\n",
        script: (ref c) { c.semanticTokens(); },
        expected: [`"data":[0,7,6,1,1,1,7,1,5,1,0,8,1,8,1,1,5,4,10,1,0,9,1,5,0,0,2,1,7,1,0,3,1,7,0,0,2,1,8,0]`],
    },
    // The temporaries of a lowered `with` and `foreach` get no token on the
    // keyword; the foreach variable is declared at its name
    {
        name: "semantic-tokens-generated",
        source: "module sem_gen;\nstruct S { int x; }\nvoid main()\n{\n    with (S()) {}\n    foreach (i; 0 .. 2) {}\n}\n",
        script: (ref c) { c.semanticTokens(); },
        expected: [`"data":[0,7,7,1,1,1,7,1,5,1,0,8,1,8,1,1,5,4,10,1,2,10,1,5,0,1,13,1,7,1]`],
    },
    // textDocument/signatureHelp resolves the enclosing call; cursor is on
    // the second argument
    {
        name: "signatureHelp-call",
        source: "module sig_test;\n\nint add(int x, int y) { return x + y; }\nvoid main() { add(1, 2); }\n",
        script: (ref c) { c.signatureHelp(3, 21); },
        expected: [`"label":"add(int x, int y)"`, `"activeParameter":1`],
    },
    // All overloads are listed; activeSignature picks the arity that fits
    {
        name: "signatureHelp-overloads",
        source: "module sig_ovl;\n\nvoid f(int x) {}\nvoid f(int x, int y) {}\nvoid main() { f(1, 2); }\n",
        script: (ref c) { c.signatureHelp(4, 19); },
        expected: [`"label":"f(int x)"`, `"label":"f(int x, int y)"`, `"activeSignature":1`, `"activeParameter":1`],
    },
    // Method call through a struct instance
    {
        name: "signatureHelp-method",
        source: "module sig_method;\n\nstruct S { int scale(int factor) { return factor; } }\nvoid main() { S s; s.scale(2); }\n",
        script: (ref c) { c.signatureHelp(3, 27); },
        expected: [`"label":"scale(int factor)"`, `"activeParameter":0`],
    },
    // UFCS call: the receiver is the signature's first parameter, so
    // activeParameter skips past it
    {
        name: "signatureHelp-ufcs",
        source: "module sig_ufcs;\n\nstruct V { int x; }\nint scaled(V v, int f) { return v.x * f; }\nvoid main() { V v; v.scaled(2); }\n",
        script: (ref c) { c.signatureHelp(4, 28); },
        expected: [`"label":"scaled(V v, int f)"`, `"activeParameter":1`],
    },
    // Outside any call, no signatures are offered
    {
        name: "signatureHelp-nocall",
        source: "module sig_none;\n\nvoid f() {}\n",
        script: (ref c) { c.signatureHelp(2, 0); },
        expected: [`"signatures":[]`],
    },
    // unittest bodies are analyzed too (-lsp implies -unittest)
    {
        name: "signatureHelp-unittest",
        source: "module sig_ut;\n\nint tw(int x) { return x; }\nunittest { int y = tw(1); }\n",
        script: (ref c) { c.signatureHelp(3, 22); },
        expected: [`"label":"tw(int x)"`, `"activeParameter":0`],
    },
    // Parameter storage classes appear in the signature labels
    {
        name: "signatureHelp-ref",
        source: "module sig_ref;\n\nvoid f(ref int x, float y) {}\nvoid main() { int a; f(a, 1); }\n",
        script: (ref c) { c.signatureHelp(3, 26); },
        expected: [`"label":"f(ref int x, float y)"`, `"label":"ref int x"`, `"activeParameter":1`],
    },
    // A struct constructor call shows the constructor named after the struct
    {
        name: "signatureHelp-ctor",
        source: "module sig_ctor;\n\nstruct C { int a; this(int a, int b) { this.a = a + b; } }\nvoid main() { auto c = C(1, 2); }\n",
        script: (ref c) { c.signatureHelp(3, 25); },
        expected: [`"label":"C(int a, int b)"`, `"activeParameter":0`],
    },
    // textDocument/documentSymbol returns a hierarchical symbol tree
    {
        name: "documentSymbol-tree",
        source: "module docsym;\n\nstruct S { int field; void method() {} }\nint gvar;\nvoid gfunc() {}\nenum E { a, b }\n",
        script: (ref c) { c.documentSymbol(); },
        expected: [`"name":"S","kind":23`, `"name":"field","kind":8`, `"name":"method","kind":6`,
                   `"name":"gvar","kind":13`, `"name":"gfunc","kind":12`, `"name":"E","kind":10`,
                   `"name":"a","kind":22`, `"children":[`],
    },
    // Module-level `@safe:` / `private` wrap declarations in AttribDeclarations;
    // documentSymbol looks through them
    {
        name: "documentSymbol-attrib",
        source: "module docsym_attrib;\n@safe:\n\nprivate enum N = 3;\nvoid f() {}\n",
        script: (ref c) { c.documentSymbol(); },
        expected: [`"name":"N","kind":13`, `"name":"f","kind":12`],
    },
    // Constructors appear as `this` with the Constructor kind
    {
        name: "documentSymbol-ctor",
        source: "module docsym_ctor;\n\nstruct C { int a; this(int a) { this.a = a; } }\n",
        script: (ref c) { c.documentSymbol(); },
        expected: [`"name":"this","kind":9`],
    },
    // Go-to-definition on a struct literal jumps to the struct
    {
        name: "definition-structliteral",
        source: "module def_lit;\n\nstruct P { int x; float y; }\nvoid main() { P p = P(1, 2); }\n",
        script: (ref c) { c.definition(3, 20); },
        expected: [`"line":2`, `"character":7`],
    },
    // textDocument/references lists the declaration and every use in the file
    {
        name: "references-var",
        source: "module refs_test;\n\nint x;\nvoid main() { x = 1; int y = x + x; }\n",
        script: (ref c) { c.references(2, 4); },
        expected: [`{"line":2,"character":4}`, `{"line":3,"character":14}`,
                   `{"line":3,"character":29}`, `{"line":3,"character":33}`],
    },
    // A UFCS use site is found and its range points at the identifier, not the dot
    {
        name: "references-ufcs",
        source: "module refs_ufcs;\n\nstruct V { int x; }\nint norm(V v) { return v.x; }\nvoid main() { V v; int n = v.norm(); }\n",
        script: (ref c) { c.references(3, 5); },
        expected: [`{"line":3,"character":4}`, `{"line":4,"character":29}`],
    },
    // references works from a use site and finds method calls by identity
    {
        name: "references-method",
        source: "module refs_method;\n\nstruct S { void go() {} }\nvoid main() { S s; s.go(); s.go(); }\n",
        script: (ref c) { c.references(3, 21); },
        expected: [`{"line":2,"character":16}`, `{"line":3,"character":21}`, `{"line":3,"character":29}`],
    },
    // publishDiagnostics is pushed from didOpen; the error here should surface
    {
        name: "diagnostics-error",
        source: "module diag_err;\n\nint x = undefinedSymbol;\n",
        script: (ref c) {},
        expected: [`"method":"textDocument/publishDiagnostics"`, `undefined identifier`, `"severity":1`],
    },
    // A clean source publishes an empty diagnostics array
    {
        name: "diagnostics-clean",
        source: "module diag_ok;\n\nint x = 1;\n",
        script: (ref c) {},
        expected: [`"method":"textDocument/publishDiagnostics"`, `"diagnostics":[]`],
    },
    // Deprecations are warnings tagged Deprecated (2), with the declaration
    // as related information
    {
        name: "diagnostics-deprecation",
        source: "module diag_dep;\n\ndeprecated(\"use fresh\") void old() {}\nvoid main() { old(); }\n",
        script: (ref c) {},
        expected: ["\"severity\":2,\"message\":\"function `diag_dep.old` is deprecated - use fresh\",\"tags\":[2],\"relatedInformation\":[{\"location\":{\"uri\":\"file://",
                   "\"message\":\"`old` is declared here\""],
    },
    // Supplemental messages with a location become relatedInformation
    {
        name: "diagnostics-related",
        source: "module diag_rel;\n\nvoid f(int a) {}\nvoid main() { f(\"x\"); }\n",
        script: (ref c) {},
        expected: [`"relatedInformation":[`, `"range":{"start":{"line":2,"character":5}`, `declared here`],
    },
    // A failing static assert calls fatal(), which abandons the analysis
    // instead of ending the server
    {
        name: "diagnostics-fatal",
        source: "module diag_fatal;\n\nstatic assert(0);\nvoid f() {}\n",
        script: (ref c) { c.documentSymbol(); },
        expected: ["static assert:  `0` is false", `"name":"f"`],
    },
    // CTFE skips a function whose body has a nested statement with errors
    {
        name: "diagnostics-ctfe-nested-error",
        source: "module diag_ctfe;\n\nalias bad = undefined;\nenum x = () {\n    if (true)\n        bad();\n    return 0;\n}();\n",
        script: (ref c) {},
        expected: ["undefined identifier `undefined`", "CTFE failed because of previous errors"],
    },
    // Errors in an imported module are published under that module's URI
    {
        name: "diagnostics-other-file",
        source: "module diag_other;\n\nimport diag_other_helper;\n",
        script: (ref c) {},
        expected: [`diag_other_helper.d","diagnostics":[{"range":{"start":{"line":1,"character":8}`, "undefined identifier `nope`"],
        extraName: "diag_other_helper",
        extraSource: "module diag_other_helper;\nint x = nope;\n",
    },
    // An incremental didChange (with a range) patches the document instead
    // of replacing it with the fragment
    {
        name: "didchange-incremental",
        source: "module inc;\n\nint x = undefinedSymbol;\n",
        script: (ref c) { c.didChangeRange(2, 8, 2, 23, "1"); c.hover(2, 4); },
        expected: [`undefined identifier`, `"diagnostics":[]`, "```d\\nint x = 1\\n```"],
    },
    // A runtime hook generated in one analysis (`_aApply` for decoding
    // foreach) is generated again in the next, with that analysis's types
    {
        name: "reanalysis-runtime-hook",
        source: "module rehook;\n\nvoid f()\n{\n    foreach (dchar c; \"abc\") {}\n}\n",
        script: (ref c) {
            c.didChange("module rehook;\n\nvoid g()\n{\n    foreach (dchar c; \"abc\") {}\n}\n");
            c.documentSymbol();
        },
        expected: [`"name":"g"`],
    },
    // Types cached by the frontend in one analysis aren't reused by the next
    {
        name: "reanalysis-cached-types",
        source: reanalysisSource,
        script: (ref c) { c.didChange(reanalysisSource ~ "\n"); c.documentSymbol(); },
        expected: [`undefined identifier`, `"name":"f"`],
        absent: [`must have signature`, `error instantiating`, `boolean value`],
    },
    // An import of a document that is open in the editor sees the editor's
    // text, not the file on disk
    {
        name: "import-open-document",
        source: "module imp_open;\n\nimport imp_open_helper;\nvoid main()\n{\n    fro\n}\n",
        script: (ref c) {
            c.didOpenOther("imp_open_helper", "module imp_open_helper;\nint fromDisk;\nint fromEditor;\n");
            c.completion(5, 7);
        },
        expected: [`"label":"fromEditor"`],
        extraName: "imp_open_helper",
        extraSource: "module imp_open_helper;\nint fromDisk;\n",
    },
    // An unsaved editor is analyzed under its URI
    {
        name: "untitled-document",
        source: "module untitled_main;\n",
        script: (ref c) {
            c.notify("textDocument/didOpen", `{"textDocument":{"uri":"untitled:Untitled-1","languageId":"d","version":1,"text":"int x;\nint f() { return x; }\nint g() { return z; }\n"}}`);
            c.request("textDocument/definition", `{"textDocument":{"uri":"untitled:Untitled-1"},"position":{"line":1,"character":17}}`);
        },
        expected: [
            `{"uri":"untitled:Untitled-1","range":{"start":{"line":0,"character":4}`,
            "{\"uri\":\"untitled:Untitled-1\",\"diagnostics\":[{\"range\":{\"start\":{\"line\":2,\"character\":17}",
        ],
        absent: [`non-identifier`],
    },
    // A dependency edited on disk between requests is picked up
    {
        name: "dependency-changed-on-disk",
        source: "module dep_disk;\n\nimport dep_disk_helper;\nvoid main()\n{\n    fre\n}\n",
        script: (ref c) {
            c.await(c.completion(5, 7));
            c.writeFile("dep_disk_helper", "module dep_disk_helper;\nint fresh;\n");
            c.completion(5, 7);
        },
        expected: [`"method":"client/registerCapability"`, `"label":"fresh"`],
        extraName: "dep_disk_helper",
        extraSource: "module dep_disk_helper;\nint stale;\n",
    },
    // Unknown requests get a MethodNotFound error; shutdown answers null
    {
        name: "protocol-lifecycle",
        source: "module proto;\n",
        script: (ref c) { c.request("foo/bar", `{}`); c.request("shutdown", `null`); },
        expected: [`"error":{"code":-32601,"message":"method not found: foo/bar"}`, `"id":3,"result":null}`],
    },
    // textDocument/documentHighlight marks the references in the document
    {
        name: "document-highlight",
        source: "module hl;\n\nint x;\nvoid main() { x = 1; }\n",
        script: (ref c) { c.documentHighlight(3, 14); },
        expected: [`{"range":{"start":{"line":2,"character":4},"end":{"line":2,"character":5}},"kind":1}`,
                   `{"range":{"start":{"line":3,"character":14},"end":{"line":3,"character":15}},"kind":1}`],
    },
    // textDocument/rename of a local rewrites every reference in the file
    {
        name: "rename-local",
        source: "module ren;\n\nvoid main() { int abc = 1; abc++; }\n",
        script: (ref c) { c.rename(2, 27, "xyz"); },
        expected: [`{"changes":{"file://`, `{"range":{"start":{"line":2,"character":18},"end":{"line":2,"character":21}},"newText":"xyz"}`,
                   `{"range":{"start":{"line":2,"character":27},"end":{"line":2,"character":30}},"newText":"xyz"}`],
    },
    // A symbol that other files could use isn't renamed, since only this
    // file would be updated
    {
        name: "rename-refused-public",
        source: "module ren_pub;\n\nint pub;\nvoid main() { pub = 1; }\n",
        script: (ref c) { c.rename(3, 14, "q"); },
        expected: [`"error":{"code":-32803,"message":"cannot rename a symbol that may be used from other files"}`],
    },
    // Columns are UTF-16 code units by default: the emoji counts as two,
    // so `y` is at character 19 rather than byte 21
    {
        name: "utf16-columns",
        source: "module utf;\n\nauto s = \"\U0001F600\"; int y;\nvoid main() { y = 1; }\n",
        script: (ref c) { c.hover(2, 19); c.definition(3, 14); },
        expected: ["```d\\nint y\\n```", `"range":{"start":{"line":2,"character":19},"end":{"line":2,"character":20}}`],
    },
    // References on a template function include calls of its instances
    {
        name: "references-template-call",
        source: "module refs_tpl;\n\nvoid gen(T)(T v) {}\nvoid main() { gen(1); }\n",
        script: (ref c) { c.references(2, 6); },
        expected: [`{"line":2,"character":5}`, `{"line":3,"character":14}`],
    },
    {
        name: "diagnostics-cap",
        source: manyErrors(),
        script: (ref c) {},
        expected: [`too many diagnostics, further messages suppressed`],
    },
    // didChange reanalyzes: the error from didOpen disappears once the
    // document is edited to something valid (exercises repeated analysis)
    {
        name: "diagnostics-didchange",
        source: "module diag_change;\n\nint x = undefinedSymbol;\n",
        script: (ref c) { c.didChange("module diag_change;\n\nint x = 1;\n"); },
        expected: [`undefined identifier`, `"diagnostics":[]`],
    },
    // A method called without an explicit `this.` is still found, with the
    // range on the identifier rather than the call's parenthesis
    {
        name: "references-implicit-this",
        source: "module refs_impthis;\n\nclass C\n{\n    void act() {}\n    void step() { act(); }\n}\n",
        script: (ref c) { c.references(4, 9); },
        expected: [`{"line":4,"character":9}`, `{"line":5,"character":18}`],
    },
    // Enum member uses are constant-folded out of the AST; the fold hook
    // still records them (initializer, comparison, case label), and the
    // cursor resolves on a folded use site
    {
        name: "references-enum-member",
        source: "module refs_enum;\n\nenum E { one, two }\nE g = E.one;\nvoid f()\n{\n    E l = E.two;\n    if (l == E.one) {}\n    switch (l) { case E.one: break; default: break; }\n}\n",
        script: (ref c) { c.references(7, 16); },
        expected: [`{"line":2,"character":9}`, `{"line":3,"character":8}`,
                   `{"line":7,"character":15}`, `{"line":8,"character":24}`],
    },
    // Manifest constant uses survive constant folding too
    {
        name: "references-manifest",
        source: "module refs_manifest;\n\nenum dt = 2;\nint f() { return dt + dt; }\n",
        script: (ref c) { c.references(2, 5); },
        expected: [`{"line":2,"character":5}`, `{"line":3,"character":17}`,
                   `{"line":3,"character":22}`],
    },
    // From the constructor declaration: the decl range spans `this` and a
    // `new C(...)` use points at the class name
    {
        name: "references-ctor-new",
        source: "module refs_ctor;\n\nclass C\n{\n    this(int a) {}\n}\nvoid f() { auto c = new C(1); }\n",
        script: (ref c) { c.references(4, 4); },
        expected: [`"start":{"line":4,"character":4},"end":{"line":4,"character":8}`,
                   `"start":{"line":6,"character":24},"end":{"line":6,"character":25}`],
    },
    // Go-to-definition on `new C` jumps to the constructor
    {
        name: "definition-new",
        source: "module def_new;\n\nclass C\n{\n    this(int a) {}\n}\nvoid f() { auto c = new C(1); }\n",
        script: (ref c) { c.definition(6, 24); },
        expected: [`"line":4`, `"character":4`],
    },
    // References on a struct include struct literal calls
    {
        name: "references-structliteral",
        source: "module refs_slit;\n\nstruct P { int x; }\nvoid f() { P p = P(3); }\n",
        script: (ref c) { c.references(2, 7); },
        expected: [`{"line":2,"character":7}`, `{"line":3,"character":17}`],
    },
    // A parameter is found from its declaration in the signature
    {
        name: "references-param",
        source: "module refs_param;\n\nint f(int abc) { return abc * abc; }\n",
        script: (ref c) { c.references(2, 10); },
        expected: [`{"line":2,"character":10}`, `{"line":2,"character":24}`,
                   `{"line":2,"character":30}`],
    },
    // A foreach variable's declaration location is the variable name,
    // not the `foreach` keyword
    {
        name: "references-foreach-var",
        source: "module refs_feach;\n\nvoid f()\n{\n    int[3] a;\n    foreach (v; a) { int y = v; }\n}\n",
        script: (ref c) { c.references(5, 13); },
        expected: [`{"line":5,"character":13}`, `{"line":5,"character":29}`],
    },
    // A statement after an error in a nested block keeps its analysis
    {
        name: "definition-after-nested-error",
        source: "module refs_err;\n\nint g() { return 3; }\nvoid f()\n{\n    if (true)\n    {\n        auto e = undefinedXYZ;\n        int y = g();\n    }\n}\n",
        script: (ref c) { c.definition(8, 16); },
        expected: [`"line":2`, `"character":4`],
    },
    // A body skipped by semantic still holds the parser's attributed declarations
    {
        name: "semantic-tokens-unanalyzed-body",
        source: "module sem_unan;\nvoid f(Undef u)\n{\n    @(1) int a, b;\n}\n",
        script: (ref c) { c.semanticTokens(); },
        expected: [`"data":[`],
    },
    // References on a struct include type names written in declarations
    {
        name: "references-type-use",
        source: "module refs_type;\n\nstruct Vec { int x; }\nVec add(Vec a) { Vec r; return r; }\n",
        script: (ref c) { c.references(2, 7); },
        expected: [`{"line":2,"character":7}`, `{"line":3,"character":0}`,
                   `{"line":3,"character":8}`, `{"line":3,"character":17}`],
    },
    // Go-to-definition on an enum type name written in a declaration
    {
        name: "definition-enum-type-use",
        source: "module def_enumtype;\n\nenum State { IDLE, BUSY }\nvoid f() { State s; }\n",
        script: (ref c) { c.definition(3, 11); },
        expected: [`"line":2`, `"character":5`],
    },
    // References on a type used for static member access `G.f()`
    {
        name: "references-type-static-access",
        source: "module refs_statictype;\n\nstruct G { static int f(int x) { return x; } }\nvoid h() { int y = G.f(1); }\n",
        script: (ref c) { c.references(2, 7); },
        expected: [`{"line":2,"character":7}`, `{"line":3,"character":19}`],
    },
    // References on a static member function called via the type name
    {
        name: "references-static-member-call",
        source: "module refs_staticfn;\n\nstruct G { static int f(int x) { return x; } }\nvoid h() { int y = G.f(1); }\n",
        script: (ref c) { c.references(2, 22); },
        expected: [`{"line":2,"character":22}`, `{"line":3,"character":21}`],
    },
    // The body of a foreach whose aggregate has errors stays navigable
    {
        name: "references-error-foreach",
        source: "module refs_errfeach;\n\nint g(int x) { return x; }\nvoid f()\n{\n    int total;\n    foreach (v; noSuchThing) { total = g(total); }\n}\n",
        script: (ref c) { c.references(5, 8); },
        expected: [`{"line":5,"character":8}`, `{"line":6,"character":31}`,
                   `{"line":6,"character":41}`],
    },
    // Uses of the error-typed loop variable itself are found
    {
        name: "references-error-foreach-var",
        source: "module refs_errfvar;\n\nvoid f()\n{\n    foreach (num; noSuchThing) { int y = num + num; }\n}\n",
        script: (ref c) { c.references(4, 13); },
        expected: [`{"line":4,"character":13}`, `{"line":4,"character":41}`,
                   `{"line":4,"character":47}`],
    },
    // The callee of a call whose arguments have errors is still a reference,
    // also through an assignment whose left-hand side has errors
    {
        name: "references-callee-error-args",
        source: "module refs_errcall;\n\nstruct G { static int f(int x) { return x; } }\nvoid h()\n{\n    foreach (num; noSuchThing) { num.member = G.f(num.val); }\n}\n",
        script: (ref c) { c.references(2, 22); },
        expected: [`{"line":2,"character":22}`, `{"line":5,"character":48}`],
    },
    // Completion on a function parameter's members
    {
        name: "completion-param",
        source: "module comp_param;\n\nstruct P { int health; void jump() {} }\nvoid f(P p)\n{\n    p.jump();\n}\n",
        script: (ref c) { c.completion(5, 6); },
        expected: [`"label":"health"`, `"label":"jump"`],
    },
    // Completion on a dangling `p.` at the end of a block while editing
    {
        name: "completion-dangling-dot",
        source: "module comp_dangle;\n\nstruct P { int health; void jump() {} }\nvoid f(P p)\n{\n    p.\n}\n",
        script: (ref c) { c.completion(5, 6); },
        expected: [`"label":"health"`, `"label":"jump"`],
    },
    // A dangling `p.` followed by more statements doesn't swallow them
    {
        name: "recovery-dangling-dot-next-stmt",
        source: "module rec_dangle;\n\nstruct P { int health; void jump() {} }\nvoid f(P p)\n{\n    p.\n    int x = 5;\n    p.jump();\n}\n",
        script: (ref c) { c.references(6, 8); c.definition(7, 6); },
        expected: [`{"line":6,"character":8}`, `"line":2,"character":28`],
    },
    // An unreadable import doesn't abort analysis of the rest of the module
    {
        name: "recovery-bad-import",
        source: "module rec_import;\n\nimport doesnotexist;\n\nstruct Item { int num; }\nvoid use()\n{\n    Item i;\n    i.num = 3;\n}\n",
        script: (ref c) { c.definition(8, 7); },
        expected: [`"line":4,"character":18`],
    },
    // An unclosed call paren doesn't swallow the following function, and
    // signatureHelp still resolves the callee on both sides
    {
        name: "signaturehelp-unclosed-call",
        source: "module sig_unclosed;\n\nvoid take(int count, string label) {}\nvoid caller()\n{\n    take(\n}\nvoid caller2()\n{\n    take(1, \"a\");\n}\n",
        script: (ref c) { c.signatureHelp(5, 9); c.signatureHelp(9, 12); },
        expected: [`take(int count, string label)`, `"activeParameter":1`],
    },
    // The callee of a call that fails overload resolution stays navigable
    {
        name: "definition-callee-bad-args",
        source: "module def_badargs;\n\nvoid take(int count, string label) {}\nvoid caller()\n{\n    take(1);\n}\n",
        script: (ref c) { c.definition(5, 5); },
        expected: [`"line":2,"character":5`],
    },
    {
        name: "signatureHelp-too-few-args",
        source: "module sig_few;\n\nvoid take(int count, string label) {}\nvoid caller()\n{\n    take(1, );\n}\n",
        script: (ref c) { c.signatureHelp(5, 9); },
        expected: [`"label":"take(int count, string label)"`],
    },
    {
        name: "signatureHelp-ufcs-unclosed",
        source: "module sig_ufcs_open;\n\nstruct T {}\nint sem(T t, int loc, string sc) { return 0; }\nvoid f(T t)\n{\n    t.sem(\n    return;\n}\n",
        script: (ref c) { c.signatureHelp(6, 10); },
        expected: [`"label":"sem(T t, int loc, string sc)"`, `"activeParameter":1`],
    },
    {
        name: "signatureHelp-inner-call-ended",
        source: "module sig_inner;\n\nint foo(int a, int b) { return a; }\nint bar(int c) { return c; }\nvoid f() { foo(bar(1), 2); }\n",
        script: (ref c) { c.signatureHelp(4, 23); },
        expected: [`"label":"foo(int a, int b)"`, `"activeParameter":1`],
        absent: ["bar(int c)"],
    },
    {
        name: "definition-failed-call-receiver",
        source: "module def_recv;\n\nstruct T {}\nint sem(T t, int loc, string sc) { return 0; }\nvoid f(T t, int x)\n{\n    t.sem(x, );\n}\n",
        script: (ref c) { c.definition(6, 4); c.definition(6, 10); },
        expected: [`"line":4,"character":9`, `"line":4,"character":16`],
    },
    {
        name: "recovery-return-dangling-dot",
        source: "module rec_ret;\n\nstruct P { static int get() { return 1; } }\nint f(int x)\n{\n    if (x)\n    {\n        return P.\n    }\n    return 0;\n}\nint g() { return P.get(); }\n",
        script: (ref c) { c.completion(7, 17); c.definition(11, 19); },
        expected: [`"label":"get"`, `"line":2,"character":22`],
        absent: ["End of File"],
    },
    {
        name: "recovery-unmatched-brace",
        source: "module rec_brace;\n\nint before;\nvoid f()\n{\n}\n}\nint after;\nvoid g() { after = before; }\n",
        script: (ref c) { c.definition(8, 11); c.definition(8, 20); },
        expected: [`"line":7,"character":4`, `"line":2,"character":4`],
    },
    {
        name: "recovery-missing-semicolon-next-line",
        source: "module rec_semi;\n\nint g(int x) { return x; }\nvoid f(int x)\n{\n    x = g(x)\n    if (x != 0)\n        x = g(x);\n}\n",
        script: (ref c) { c.definition(7, 12); },
        expected: ["found `if` when expecting `;`", `"line":2,"character":4`],
        absent: ["found `!=`"],
    },
    {
        name: "recovery-missing-template-argument",
        source: "module rec_tiarg;\n\ntemplate T(alias a) { enum T = true; }\nstatic if (T!{ return 1; })\n",
        script: (ref c) { c.hover(2, 9); },
        expected: ["template argument expected following `!`"],
    },
    // Gagged speculative errors (foreach range rewrite attempts) don't leak
    // into diagnostics or break foreach over ranges
    {
        name: "completion-range-foreach",
        source: "module comp_range;\n\nstruct D { int id; void dig() {} }\nstruct R { D[] items; bool empty() { return true; } D front() { return items[0]; } void popFront() {} }\nR all() { return R(); }\nvoid f()\n{\n    foreach (o; all())\n    {\n        o.dig();\n    }\n}\n",
        script: (ref c) { c.completion(9, 10); },
        expected: [`"label":"id"`, `"label":"dig"`],
    },
];

// ----------------------------------------------------------------------------
// LSP test framework
// ----------------------------------------------------------------------------

string manyErrors()
{
    string s = "module diag_cap;\n";
    foreach (i; 0 .. 1500)
        s ~= format("int x%d = undefined%d;\n", i, i);
    return s;
}

void runCase(ref const Case tc)
{
    auto client = LspClient.start(tc.name, tc.source, tc.extraName, tc.extraSource);
    tc.script(client);
    string output = client.finish();
    foreach (needle; tc.expected)
        assert(output.canFind(needle),
            format("[%s] expected to find:\n  %s\nin output:\n%s",
                tc.name, needle, output));
    foreach (needle; tc.absent)
        assert(!output.canFind(needle),
            format("[%s] expected NOT to find:\n  %s\nin output:\n%s",
                tc.name, needle, output));
}

/**
Drives a `dmd -lsp` subprocess with framed LSP messages.

Lifecycle: `start` spawns the server and runs initialize → didOpen so the
case starts with a known document; the script delegate then sends whatever
requests the case needs; `finish` closes stdin and returns captured stdout.
*/
struct LspClient
{
    private ProcessPipes pipes;
    private int nextId = 1;
    private string uri;
    private string sourcePath;
    private string dir;

    // `file:///C:/x.d` on Windows: a backslash is no URI separator and a JSON escape
    private static string fileUri(string path)
    {
        version (Windows)
            return "file:///" ~ path.replace("\\", "/");
        else
            return "file://" ~ path;
    }

    static LspClient start(string caseName, string source, string extraName = null, string extraSource = null)
    {
        // Write the source to a per-case file so the server can resolve `file://` URIs.
        const dir = buildPath(Vars.OUTPUT_BASE, "lsp");
        if (!exists(dir))
            mkdirRecurse(dir);
        const path = buildPath(dir, caseName ~ ".d");
        std.file.write(path, source);
        if (extraName)
            std.file.write(buildPath(dir, extraName ~ ".d"), extraSource);

        LspClient c;
        c.dir = dir;
        c.sourcePath = path;
        c.uri = fileUri(path);
        c.pipes = pipeProcess([DMD(), "-lsp", "-I" ~ dir], Redirect.stdin | Redirect.stdout);

        c.request("initialize", `{"processId":1,"capabilities":{}}`);
        c.notify("initialized", `{}`);
        c.notify("textDocument/didOpen", format(
            `{"textDocument":{"uri":"%s","languageId":"d","version":1,"text":%s}}`,
            c.uri, jsonEscape(source)));
        return c;
    }

    // textDocument/hover at (line, character) — both 0-based, per LSP.
    void hover(int line, int character)
    {
        request("textDocument/hover", positionParams(line, character));
    }

    void definition(int line, int character)
    {
        request("textDocument/definition", positionParams(line, character));
    }

    int completion(int line, int character)
    {
        return request("textDocument/completion", positionParams(line, character));
    }

    void signatureHelp(int line, int character)
    {
        request("textDocument/signatureHelp", positionParams(line, character));
    }

    void documentSymbol()
    {
        request("textDocument/documentSymbol", format(`{"textDocument":{"uri":"%s"}}`, uri));
    }

    void references(int line, int character)
    {
        request("textDocument/references", positionParams(line, character));
    }

    void semanticTokens()
    {
        request("textDocument/semanticTokens/full", format(
            `{"textDocument":{"uri":"%s"}}`, uri));
    }

    // Replace the document's content (textDocumentSync Full)
    void didChange(string newText)
    {
        notify("textDocument/didChange", format(
            `{"textDocument":{"uri":"%s","version":2},"contentChanges":[{"text":%s}]}`,
            uri, jsonEscape(newText)));
    }

    // Replace a range of the document (incremental change)
    void didChangeRange(int startLine, int startChar, int endLine, int endChar, string newText)
    {
        notify("textDocument/didChange", format(
            `{"textDocument":{"uri":"%s","version":2},"contentChanges":[{"range":{"start":{"line":%d,"character":%d},"end":{"line":%d,"character":%d}},"text":%s}]}`,
            uri, startLine, startChar, endLine, endChar, jsonEscape(newText)));
    }

    // Open another module (next to the source) in the editor with the given text
    void didOpenOther(string moduleName, string text)
    {
        notify("textDocument/didOpen", format(
            `{"textDocument":{"uri":"%s","languageId":"d","version":1,"text":%s}}`,
            fileUri(buildPath(dir, moduleName ~ ".d")), jsonEscape(text)));
    }

    // Overwrite a module's file on disk, as the client's file watcher reports
    void writeFile(string moduleName, string text)
    {
        const path = buildPath(dir, moduleName ~ ".d");
        std.file.write(path, text);
        notify("workspace/didChangeWatchedFiles",
            format(`{"changes":[{"uri":"%s","type":2}]}`, fileUri(path)));
    }

    void documentHighlight(int line, int character)
    {
        request("textDocument/documentHighlight", positionParams(line, character));
    }

    void rename(int line, int character, string newName)
    {
        request("textDocument/rename", format(
            `{"textDocument":{"uri":"%s"},"position":{"line":%d,"character":%d},"newName":%s}`,
            uri, line, character, jsonEscape(newName)));
    }

    private string positionParams(int line, int character)
    {
        return format(
            `{"textDocument":{"uri":"%s"},"position":{"line":%d,"character":%d}}`,
            uri, line, character);
    }

    // Send a request that expects a response (assigns an id).
    int request(string method, string paramsJson)
    {
        const id = nextId++;
        writeMessage(format(
            `{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}`,
            id, method, paramsJson));
        return id;
    }

    // Send a notification (no id, no response expected).
    void notify(string method, string paramsJson)
    {
        writeMessage(format(
            `{"jsonrpc":"2.0","method":"%s","params":%s}`,
            method, paramsJson));
    }

    private void writeMessage(string body_)
    {
        pipes.stdin.writef("Content-Length: %d\r\n\r\n%s", body_.length, body_);
        pipes.stdin.flush();
    }

    private string received;

    /// Read messages until the response to request `id` arrives
    void await(int id)
    {
        const needle = format(`"id":%d,`, id);
        for (;;)
        {
            const header = pipes.stdout.readln();
            assert(header.startsWith("Content-Length: "), "no response " ~ needle);
            pipes.stdout.readln();
            auto body_ = new char[header["Content-Length: ".length .. $].strip.to!size_t];
            pipes.stdout.rawRead(body_);
            received ~= body_;
            if (body_.canFind(needle))
                return;
        }
    }

    /// Close stdin so the server exits cleanly, then drain and return stdout.
    string finish()
    {
        pipes.stdin.close();
        auto buf = appender!string(received);
        foreach (line; pipes.stdout.byLine(KeepTerminator.yes))
            buf.put(line);
        wait(pipes.pid);
        return buf.data;
    }
}

/// Encode `s` as a JSON string literal (including surrounding quotes).
private string jsonEscape(string s)
{
    return JSONValue(s).toString();
}

// ----------------------------------------------------------------------------
// Memory stress test
// ----------------------------------------------------------------------------

/**
Hammer a single `dmd -lsp` process with many successive edit+query rounds and
assert its memory stays bounded and it never crashes.

Each round sends a `textDocument/didChange` (full re-parse + semantic analysis)
followed by a `textDocument/completion`, mimicking a user typing. The server is
launched under a hard 16 GiB address-space cap (`ulimit -v`) so that if it does
leak without bound, the allocation fails inside dmd and the process exits with
an error — rather than growing until the OS OOM killer fires and takes down
unrelated processes on the machine.

The document keeps a fixed line layout (only a numeric literal changes) so the
completion cursor position stays valid across every round.
*/
void runStress()
{
    version (linux)
    {
        enum size_t memCapKiB = 16 * 1024 * 1024; // 16 GiB RLIMIT_AS
        enum int rounds = 600;
        // Peak RSS on this tiny module stays around 30 MiB. A leak that retains
        // every analysis blows past this limit within a few hundred rounds.
        // The 16 GiB cap above is the hard backstop.
        enum size_t peakLimitKiB = 256 * 1024; // 256 MiB

        const dir = buildPath(Vars.OUTPUT_BASE, "lsp");
        if (!exists(dir))
            mkdirRecurse(dir);
        const path = buildPath(dir, "stress.d");
        const uri = "file://" ~ path;

        string sourceFor(int n)
        {
            return format(
                "module stress;\n\n"
              ~ "struct S { int field; void method() {} }\n\n"
              ~ "int compute() { return %d; }\n\n"
              ~ "void main() {\n    S s;\n    s.\n}\n"
              ~ "enum size = 4;\nbyte[size] buffer;\n", n);
        }

        std.file.write(path, sourceFor(0));

        // exec keeps the PID stable across the shell, so /proc/<pid> below is dmd.
        auto pipes = pipeProcess(
            ["/bin/sh", "-c", format("ulimit -v %d; exec '%s' -lsp", memCapKiB, DMD())],
            Redirect.stdin | Redirect.stdout);
        const pid = pipes.pid.processID;

        // Drain stdout on a background thread; if we let the OS pipe buffer fill
        // while we keep writing requests, both sides would deadlock.
        auto drainer = new Drainer(pipes.stdout);
        drainer.start();

        int nextId = 1;
        void writeMessage(string body_)
        {
            pipes.stdin.writef("Content-Length: %d\r\n\r\n%s", body_.length, body_);
            pipes.stdin.flush();
        }
        void request(string method, string paramsJson)
        {
            writeMessage(format(`{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}`,
                nextId++, method, paramsJson));
        }
        void notify(string method, string paramsJson)
        {
            writeMessage(format(`{"jsonrpc":"2.0","method":"%s","params":%s}`, method, paramsJson));
        }

        request("initialize", `{"processId":1,"capabilities":{}}`);
        notify("initialized", `{}`);
        notify("textDocument/didOpen", format(
            `{"textDocument":{"uri":"%s","languageId":"d","version":1,"text":%s}}`,
            uri, jsonEscape(sourceFor(0))));

        size_t peakKiB = 0;
        foreach (i; 0 .. rounds)
        {
            notify("textDocument/didChange", format(
                `{"textDocument":{"uri":"%s","version":%d},"contentChanges":[{"text":%s}]}`,
                uri, i + 2, jsonEscape(sourceFor(i + 1))));
            // Member completion after `s.` (line 8, char 6 — 4 spaces + "s.")
            request("textDocument/completion", format(
                `{"textDocument":{"uri":"%s"},"position":{"line":8,"character":6}}`, uri));

            if (i % 200 == 0)
            {
                const rss = readVmHWM(pid);
                if (rss == 0)
                    assert(false, format("stress: server exited early (after ~%d rounds)", i));
                if (rss > peakKiB)
                    peakKiB = rss;
                assert(rss <= peakLimitKiB, format(
                    "stress: memory grew to %d KiB after %d rounds (limit %d KiB) — likely a leak",
                    rss, i, peakLimitKiB));
            }
        }

        const finalRss = readVmHWM(pid);
        if (finalRss > peakKiB)
            peakKiB = finalRss;

        pipes.stdin.close();
        drainer.join();
        const status = wait(pipes.pid);

        const output = drainer.data.data;
        const completions = output.count(`"isIncomplete":false`);

        assert(status == 0, format("stress: server exited with status %d", status));
        assert(!output.canFind("out of memory"),
            "stress: server reported out of memory");
        assert(completions >= rounds, format(
            "stress: got %d completion responses, expected >= %d", completions, rounds));
        assert(output.canFind(`"label":"field"`),
            "stress: completion stopped returning members");

        writefln("  stress: %d rounds, peak RSS %.1f MiB, %d completions",
            rounds, peakKiB / 1024.0, completions);
    }
    else
    {
        writefln("  stress: skipped (memory cap + /proc are Linux-only)");
    }
}

version (linux)
{
    /// Peak resident set size (VmHWM, KiB) of `pid`, or 0 if it has exited.
    private size_t readVmHWM(int pid)
    {
        import std.string : lineSplitter, startsWith, strip, split;
        string status;
        try
            status = std.file.readText(format("/proc/%d/status", pid));
        catch (Exception)
            return 0;
        foreach (line; status.lineSplitter)
        {
            if (line.startsWith("VmHWM:"))
            {
                auto parts = line["VmHWM:".length .. $].strip.split;
                if (parts.length >= 1)
                    return parts[0].to!size_t;
            }
        }
        return 0;
    }

    import core.thread : Thread;
    import std.stdio : File;

    /// Background thread that drains a pipe into a buffer to avoid deadlock.
    private final class Drainer : Thread
    {
        private File src;
        private Appender!(char[]) buf;

        this(File src)
        {
            this.src = src;
            super(&run);
        }

        Appender!(char[]) data() { return buf; }

        private void run()
        {
            ubyte[8192] tmp;
            while (true)
            {
                auto chunk = src.rawRead(tmp[]);
                if (chunk.length == 0)
                    break;
                buf.put(cast(char[]) chunk);
            }
        }
    }
}
