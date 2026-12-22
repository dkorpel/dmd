/**
Analyzes a module from documents held in memory, for editor tooling

Keeps the result of the last analysis, with its diagnostics and the occurrences
of every resolved symbol in it, until a document or a dependency changes.
*/
module dmd.lsp.analysis;

import core.stdc.stdio;
import core.vararg;
import dmd.common.charactertables : isidchar;
import dmd.common.outbuffer;
import dmd.dclass;
import dmd.declaration;
import dmd.denum;
import dmd.dimport;
import dmd.dinterpret : ctfeDeinitialize;
import dmd.dmodule;
import dmd.dscope;
import dmd.dstruct;
import dmd.dsymbol;
import dmd.dsymbolsem;
import dmd.dtemplate;
import dmd.errors : ErrorSinkCompiler, fatalErrorHandler;
import dmd.errorsink : ErrorKind;
import dmd.escape : EscapeState;
import dmd.expression;
import dmd.file_manager;
import dmd.func;
import dmd.globals;
import dmd.identifier;
import dmd.location;
import dmd.mtype;
import dmd.typesem : Type_init, isAggregate, toBasetype;
import dmd.root.filename;
import dmd.root.string;
import dmd.semantic2;
import dmd.semantic3;
import dmd.visitor;

/// The documents open in an editor, and the last analysis of one of them
struct Workspace
{
    /// Filename -> text of the open documents, read instead of the files on disk
    string[string] documents;

    /// Collects the diagnostics of the last analysis
    ErrorSinkLsp eSink;

    /// The last analysis, reused while its document and dependencies are unchanged
    Analysis cache;
}

/// A supplemental note attached to a diagnostic, with its own location.
struct RelatedInfo
{
    SourceLoc loc;
    string message;
}

/// One diagnostic collected from an ErrorSink callback.
/// A `loc.line` of 0 means "unknown".
struct Diagnostic
{
    SourceLoc loc;
    int severity; // 1=Error, 2=Warning, 3=Info, 4=Hint
    bool deprecation;
    string message;
    RelatedInfo[] related;
}

/// The length of the longest prefix of `s` of at most `max` bytes that ends on a character boundary
size_t utf8Trim(const(char)[] s, size_t max) nothrow @nogc
{
    if (s.length <= max)
        return s.length;
    size_t n = max;
    while (n > 0 && (s[n] & 0xC0) == 0x80)
        n--;
    return n;
}

/// ErrorSink that captures diagnostics into a list instead of printing them.
/// One instance is owned by Workspace and reused across analyses; `clear` is
/// called before each analysis run.
class ErrorSinkLsp : ErrorSinkCompiler
{
    enum maxDiagnostics = 1000;
    enum maxMessageLength = 8 * 1024;

    Diagnostic[] diagnostics;

    // whether the last error was dropped as a duplicate, so its
    // supplemental lines are dropped as well
    private bool lastDuplicate;

    private bool truncated;

    private static string formatMessage(const(char)* format, va_list ap) nothrow
    {
        OutBuffer msg;
        msg.vprintf(format, ap);
        auto text = msg.extractSlice();
        return text[0 .. utf8Trim(text, maxMessageLength)].idup;
    }

    this()
    {
        errorLimit = 0;
        useWarnings = DiagnosticReporting.inform;
    }

    private void add(SourceLoc sl, int severity, bool deprecation, const(char)* format, va_list ap) nothrow
    {
        if (diagnostics.length >= maxDiagnostics)
        {
            if (!truncated)
            {
                truncated = true;
                diagnostics ~= Diagnostic(SourceLoc.init, 1, false, "too many diagnostics, further messages suppressed");
            }
            lastDuplicate = true;
            return;
        }
        auto message = formatMessage(format, ap);
        foreach (ref d; diagnostics)
        {
            if (d.loc == sl && d.severity == severity && d.message == message)
            {
                lastDuplicate = true;
                return;
            }
        }
        lastDuplicate = false;
        diagnostics ~= Diagnostic(sl, severity, deprecation, message);
    }

    private void appendToLast(SourceLoc sl, const(char)* format, va_list ap) nothrow
    {
        if (diagnostics.length == 0 || lastDuplicate)
            return;
        auto d = &diagnostics[$ - 1];
        auto text = formatMessage(format, ap);
        if (sl.line > 0 && sl.filename.length)
        {
            d.related ~= RelatedInfo(sl, text);
            return;
        }
        if (d.message.length >= maxMessageLength)
            return;
        d.message ~= "\n" ~ text;
    }

    void clear() nothrow
    {
        diagnostics = null;
        lastDuplicate = false;
        truncated = false;
    }

    // Gagged diagnostics must not reach the client: they come from
    // rewrite attempts (e.g. `aggr` -> `aggr[]`) that the compiler discards.
    extern(C++) override void emit(const SourceLoc loc, const(char)* format, va_list ap,
        ErrorKind kind, bool supplemental, bool gagged) nothrow
    {
        if (gagged)
            return;
        if (kind == ErrorKind.message)
        {
            OutBuffer msg;
            msg.vprintf(format, ap);
            fprintf(stderr, "%s\n", msg.peekChars());
            return;
        }
        if (supplemental)
            return appendToLast(loc, format, ap);
        const asError = kind == ErrorKind.error || kind == ErrorKind.deprecation && useDeprecated == DiagnosticReporting.error;
        add(loc, asError ? 1 : 2, kind == ErrorKind.deprecation && !asError, format, ap);
    }
}

/// Whether two file names refer to the same file (one may be relative)
bool sameFile(const(char)[] a, const(char)[] b)
{
    if (a == b)
        return true;
    if (a.length == 0 || b.length == 0)
        return false;
    if (FileName.absolute(a) == FileName.absolute(b))
        return false;
    OutBuffer nameBuf;
    nameBuf.writestring(FileName.absolute(a) ? b : a);
    return FileName.toAbsolute(nameBuf.peekChars()).toDString() == (FileName.absolute(a) ? a : b);
}

// ----------------------------------------------------------------------------
// Identifier occurrences
// ----------------------------------------------------------------------------

/// A declaration or use of a named symbol in the analyzed document
struct Occurrence
{
    SourceLoc loc;
    int len;
    Dsymbol sym;
    bool declaration;
}

/// What a keyword at `loc` stands for: the inferred type of a declaration at its
/// `auto` or `const`, the type of a `typeof`, the result of a `__traits`
struct TypeHover
{
    SourceLoc loc;
    int len;
    Type type;
    Expression exp;
}

/// Collects every occurrence of a resolved symbol, and every call, in a module
extern(C++) final class OccurrenceVisitor : SemanticTimeTransitiveVisitor
{
    alias visit = typeof(super).visit;

    Occurrence[] occurrences;
    CallExp[] calls;
    TypeHover[] typeHovers;

    extern (D) void add(Loc loc, Dsymbol s, bool declaration, const(char)[] name = null)
    {
        if (loc.isValid)
            add(SourceLoc(loc), s, declaration, name);
    }

    extern (D) void add(SourceLoc sl, Dsymbol s, bool declaration, const(char)[] name = null)
    {
        if (!s || !s.ident)
            return;
        if (sl.line == 0 || sl.filename != rootFilename)
            return;
        if (name is null)
            name = writtenName(s);
        if (!isNameAt(sl, name))
            return;
        occurrences ~= Occurrence(sl, cast(int) name.length, s, declaration);
    }

    extern (D) void addDeclaration(Dsymbol s)
    {
        if (isUserNamed(s))
            add(s.loc, s, true);
    }

    /// Hovers on the storage classes (`auto`, `const`) before the name of `d`,
    /// which its type `t` is inferred with
    extern (D) void addInferred(Dsymbol d, Type t)
    {
        SourceLoc sl = SourceLoc(d.loc);
        if (!t || sl.line == 0 || sl.filename != rootFilename || sl.fileContent.length == 0
            || !isUserNamed(d) || !isNameAt(sl, d.ident.toString()))
            return;
        const text = sl.fileContent;
        size_t end = sl.fileOffset;
        for (;;)
        {
            while (end > 0 && (text[end - 1] == ' ' || text[end - 1] == '\t'))
                end--;
            size_t start = end;
            while (start > 0 && isidchar(text[start - 1]))
                start--;
            switch (text[start .. end])
            {
                case "auto", "const", "immutable", "shared", "inout", "scope", "static",
                     "enum", "ref", "__gshared", "extern", "synchronized":
                    break;
                default:
                    return;
            }
            SourceLoc kw = sl;
            kw.column -= cast(uint) (sl.fileOffset - start);
            kw.fileOffset = cast(uint) start;
            typeHovers ~= TypeHover(kw, cast(int) (end - start), t, null);
            end = start;
        }
    }

    extern (D) void addFunction(FuncDeclaration d)
    {
        addDeclaration(d);
        if (auto tf = d.type ? d.type.isTypeFunction() : null)
            addInferred(d, tf.next);
        if (d.parameters)
            foreach (p; *d.parameters)
                addDeclaration(p);
    }

    override void visit(StructDeclaration d) { addDeclaration(d); super.visit(d); }
    override void visit(ClassDeclaration d) { addDeclaration(d); super.visit(d); }
    override void visit(InterfaceDeclaration d) { addDeclaration(d); super.visit(d); }
    override void visit(EnumDeclaration d) { addDeclaration(d); super.visit(d); }
    override void visit(EnumMember em) { addDeclaration(em); super.visit(em); }
    override void visit(AliasDeclaration d) { addDeclaration(d); super.visit(d); }
    override void visit(VarDeclaration d) { addDeclaration(d); addInferred(d, d.type); super.visit(d); }
    // Like ExpStatement, so the overrides above see it (an `if (auto x = ...)`)
    override void visit(DeclarationExp e) { e.declaration.accept(this); }
    override void visit(FuncDeclaration d) { addFunction(d); super.visit(d); }
    override void visit(CtorDeclaration d) { addFunction(d); super.visit(d); }
    override void visit(FuncLiteralDeclaration d) { addFunction(d); super.visit(d); }

    override void visit(TemplateDeclaration d)
    {
        add(declarationLoc(d), d, true);
        super.visit(d);
    }

    private bool[TemplateInstance] walkedInstances;

    // Template bodies are only analyzed in their instances
    override void visit(TemplateInstance ti)
    {
        super.visit(ti);
        if (!ti.members || !ti.tempdecl || ti in walkedInstances
            || SourceLoc(ti.tempdecl.loc).filename != rootFilename)
            return;
        walkedInstances[ti] = true;
        if (auto td = ti.tempdecl.isTemplateDeclaration())
            if (ti.argsym && ti.argsym.symtab)
                foreach (tp; *td.parameters)
                    add(tp.loc, ti.argsym.symtab.lookup(tp.ident), true);
        foreach (m; *ti.members)
            m.accept(this);
    }

    override void visit(VarExp e)
    {
        if (!e.var.isSymbolDeclaration())
            add(e.loc, e.var, false);
    }

    override void visit(Module m)
    {
        if (m.md)
        {
            auto scan = NameScanner(SourceLoc(m.md.loc));
            scan.next(); // `module`
            add(scan.dotted(), m, true);
        }
        super.visit(m);
    }

    override void visit(Import imp)
    {
        if (!imp.mod)
            return;
        auto scan = NameScanner(SourceLoc(imp.loc));
        add(scan.dotted(), imp.mod, false);
        if (scan.peek != ':')
            return;
        foreach (ad; imp.aliasdecls)
        {
            scan.next();
            SourceLoc name = scan.next();
            Dsymbol target = ad.toAlias();
            if (scan.peek == '=')
            {
                add(name, target, false, ad.ident.toString());
                scan.next();
                name = scan.next();
            }
            add(name, target, false);
        }
    }

    // `&name` folded into one expression at the `&`
    override void visit(SymOffExp e)
    {
        auto scan = NameScanner(SourceLoc(e.loc));
        if (scan.peek != '&')
            return;
        scan.next();
        add(scan.next(), e.var, false);
    }

    override void visit(DotVarExp e)
    {
        Dsymbol s = e.var;
        if (auto ctor = s ? s.isCtorDeclaration() : null)
            s = ctor.isMember();
        add(e.identLoc, s, false);
        super.visit(e);
    }

    override void visit(StructLiteralExp e)
    {
        add(e.loc, e.sd, false);
        super.visit(e);
    }

    override void visit(NewExp e)
    {
        if (auto s = typeSymbolOf(e.type))
            add(e.typeLoc, e.member ? e.member : s, false, s.ident.toString());
        super.visit(e);
    }

    override void visit(ScopeExp e)
    {
        add(e.loc, e.sds, false);
        super.visit(e);
    }

    override void visit(TypeExp e)
    {
        add(e.loc, typeSymbolOf(e.type), false);
        super.visit(e);
    }

    override void visit(CallExp e)
    {
        calls ~= e;
        super.visit(e);
    }
}

/// Steps through the names and punctuation of a declaration that is only
/// located at its start, such as an import
struct NameScanner
{
    SourceLoc at;

    char peek() => at.fileOffset < at.fileContent.length ? at.fileContent[at.fileOffset] : 0;

    /// The location of the name or punctuation at `at`; moves past it and the whitespace after it
    SourceLoc next()
    {
        SourceLoc start = at;
        while (isidchar(peek) || peek >= 0x80)
            advance();
        if (at.fileOffset == start.fileOffset && peek)
            advance();
        while (peek == ' ' || peek == '\t' || peek == '\r' || peek == '\n')
            advance();
        return start;
    }

    /// The location of the last name of `a.b.c`
    SourceLoc dotted()
    {
        SourceLoc name = next();
        while (peek == '.')
        {
            next();
            name = next();
        }
        return name;
    }

    private void advance()
    {
        if (peek == '\n')
        {
            at.line++;
            at.column = 0;
        }
        at.fileOffset++;
        at.column++;
    }
}

/// Whether `name` is written at `sl`. Generated symbols, such as the temporaries
/// of a lowered `with` or `foreach`, have the loc of the code they came from.
bool isNameAt(SourceLoc sl, const(char)[] name)
{
    if (sl.fileContent.length == 0)
        return true;
    const rest = sl.fileContent[sl.fileOffset .. $];
    if (!rest.startsWith(name))
        return false;
    if (rest.length == name.length)
        return true;
    const c = rest[name.length];
    return !(isidchar(c) || c >= 0x80);
}

/// The declaration of a struct, class, interface or enum type, through one level of pointer
Dsymbol typeSymbolOf(Type t)
{
    static Dsymbol direct(Type t)
    {
        if (auto te = t.isTypeEnum())
            return te.sym;
        return t.isAggregate();
    }
    if (!t)
        return null;
    if (auto s = direct(t))
        return s;
    auto tp = t.toBasetype().isTypePointer();
    return tp ? direct(tp.next) : null;
}

/// Where the name of `s` is declared; a template's at its eponymous member
Loc declarationLoc(Dsymbol s)
{
    if (auto td = s.isTemplateDeclaration())
        if (td.onemember)
            return td.onemember.loc;
    if (auto m = s.isModule())
        if (m.md)
            return m.md.loc; // at `module`
    return s.loc;
}

/// Length of the identifier at a declaration's location
int declarationLength(Dsymbol s)
{
    if (auto m = s.isModule())
        if (m.md)
            return cast(int) "module".length;
    return s.ident ? cast(int) writtenName(s).length : 1;
}

/// The name `s` is written with in source: `this` for a constructor
const(char)[] writtenName(Dsymbol s)
{
    return s.isCtorDeclaration() ? "this" : s.ident.toString();
}

/// Whether `s` is named in source, as opposed to a compiler-generated symbol
bool isUserNamed(Dsymbol s)
{
    if (!s.ident)
        return false;
    if (auto fd = s.isFuncDeclaration())
        if (fd.isGenerated)
            return false;
    return s.isCtorDeclaration() || !s.ident.toString().startsWith("__");
}

/// Every occurrence and call in `m`, plus the uses only known through frontend hooks
OccurrenceVisitor collectOccurrences(ref Workspace ws, Module m)
{
    if (ws.cache.mod is m && ws.cache.occurrences)
        return ws.cache.occurrences;
    auto visitor = new OccurrenceVisitor();
    visitor.visit(m);
    foreach (fc; failedCalls)
    {
        if (auto dve = fc.call.e1.isDotVarExp())
            dve.e1.accept(visitor);
        else if (auto die = fc.call.e1.isDotIdExp())
            die.e1.accept(visitor);
        if (fc.call.arguments)
            foreach (arg; *fc.call.arguments)
                if (arg)
                    arg.accept(visitor);
    }
    // A hook fills in where the AST has no occurrence; where it has one, the
    // AST's is the final resolution (an overload, a template instance)
    bool[size_t] inAst;
    foreach (ref o; visitor.occurrences)
        inAst[o.loc.fileOffset] = true;
    foreach (ref o; hookRefs)
        if (o.loc.fileOffset !in inAst)
            visitor.occurrences ~= o;
    visitor.typeHovers ~= keywordHovers;
    if (ws.cache.mod is m)
        ws.cache.occurrences = visitor;
    return visitor;
}

// ----------------------------------------------------------------------------
// Analysis
// ----------------------------------------------------------------------------

/// Thrown by the fatalErrorHandler installed in analyzeModule when the compiler calls
/// fatal() during an analysis, so an unrecoverable analysis (e.g. a failed
/// `static assert`) abandons that one analysis instead of exiting the process.
/// An Error, because fatal() is nothrow.
private final class AnalysisFatal : Error
{
    this() nothrow { super("fatal() during analysis"); }
}

/// The last analysis, reused by requests on the same document text
struct Analysis
{
    const(char)[] filename;
    string text;
    Module mod;
    OccurrenceVisitor occurrences; /// computed on first use
}

/// An `e1.ident` member access recorded by `onMemberLookup`; an incomplete `e1.` has the empty identifier
struct MemberAccess
{
    Expression e1;
    Identifier ident;
    SourceLoc loc;
    SourceLoc identLoc;
}

/// A scope recorded by `onScopeEntered`: the scope symbols visible in it, innermost first
struct ScopeRecord
{
    SourceLoc loc;
    SourceLoc endloc;
    ScopeDsymbol[] chain;
}

/// A call recorded by `onFailedCall`: resolution failed, so it is not in the AST
struct FailedCall
{
    CallExp call;
    FuncDeclaration callee;
}

// What the frontend hooks recorded during the last analysis
private __gshared Occurrence[] hookRefs;
private __gshared TypeHover[] keywordHovers;
package __gshared FailedCall[] failedCalls;
package __gshared MemberAccess[] memberAccesses;
package __gshared ScopeRecord[] scopeRecords;
package __gshared const(char)[] rootFilename;

private void recordConstantFold(Dsymbol d, Loc loc)
{
    SourceLoc sl = SourceLoc(loc);
    if (sl.line == 0 || sl.filename != rootFilename || !d.ident || !isNameAt(sl, d.ident.toString()))
        return;
    const len = cast(int) d.ident.toString().length;
    // A renamed selective import stands for what it imports
    if (auto ad = d.isAliasDeclaration())
        if (ad._import)
            d = ad.toAlias();
    hookRefs ~= Occurrence(sl, len, d, false);
}

private void recordKeywordResolved(Loc loc, Type t, Expression e)
{
    SourceLoc sl = SourceLoc(loc);
    if (sl.line == 0 || sl.filename != rootFilename)
        return;
    foreach (kw; ["typeof", "__traits"])
        if (isNameAt(sl, kw))
            keywordHovers ~= TypeHover(sl, cast(int) kw.length, t, e);
}

private void recordTypeResolved(Type t, Dsymbol s, Identifier ident, Loc loc)
{
    Dsymbol ts = typeSymbolOf(t);
    if (ts && ts.ident !is ident)
        ts = null;
    if (!ts && s && s.ident is ident)
        ts = s;
    if (ts)
        recordConstantFold(ts, loc);
}

private void recordFailedCall(CallExp ce, FuncDeclaration callee)
{
    if (global.gag)
        return;
    failedCalls ~= FailedCall(ce, callee);
}

private void recordMemberLookup(Expression e1, Identifier ident, Loc loc, Loc identLoc)
{
    SourceLoc sl = SourceLoc(loc);
    if (sl.line == 0 || sl.filename != rootFilename)
        return;
    memberAccesses ~= MemberAccess(e1, ident, sl, SourceLoc(identLoc));
}

private void recordScopeEntered(Loc loc, Loc endloc, Scope* sc)
{
    SourceLoc sl = SourceLoc(loc);
    if (sl.line == 0 || sl.filename != rootFilename)
        return;
    ScopeDsymbol[] chain;
    for (Scope* s = sc; s; s = s.enclosing)
    {
        if (s.scopesym && (chain.length == 0 || chain[$ - 1] !is s.scopesym))
            chain ~= s.scopesym;
    }
    scopeRecords ~= ScopeRecord(sl, SourceLoc(endloc), chain);
}

/// Analyze the module in `filename`, or return the previous result when its text
/// and every file it depends on are unchanged. Diagnostics end up in `ws.eSink`.
/// A compiler fatal() abandons the analysis instead of exiting the process.
/// Returns: the Module, partially analyzed after a fatal(), or null on read/parse failure
/// or for a document that is not a file (empty `filename`).
Module analyzeModule(ref Workspace ws, const(char)[] filename)
{
    if (filename.length == 0)
        return null;
    string text;
    if (auto p = filename in ws.documents)
        text = *p;
    if (ws.cache.mod && ws.cache.filename == filename && ws.cache.text == text)
        return ws.cache.mod;

    deinitializeModule(ws);
    if (!ws.eSink)
        ws.eSink = new ErrorSinkLsp();
    ws.eSink.clear();
    auto savedHandler = fatalErrorHandler;
    auto savedSink = global.errorSink;
    const savedErrors = global.errors;
    fatalErrorHandler = delegate bool() { throw new AnalysisFatal(); };
    global.errorSink = ws.eSink;
    global.errors = 0;
    Module m;
    try
        analyzeModuleImpl(ws, filename, m);
    catch (AnalysisFatal) {}
    fatalErrorHandler = savedHandler;
    global.errorSink = savedSink;
    global.errors = savedErrors;

    if (m)
        ws.cache = Analysis(filename, text, m);
    return m;
}

/// Sets `m` as soon as it is parsed, so it survives a fatal() during semantic
private void analyzeModuleImpl(ref Workspace ws, const(char)[] filename, out Module m)
{
    Module._init();
    onConstantFold = &recordConstantFold;
    onTypeResolved = &recordTypeResolved;
    onFailedCall = &recordFailedCall;
    onKeywordResolved = &recordKeywordResolved;
    onMemberLookup = &recordMemberLookup;
    onScopeEntered = &recordScopeEntered;

    foreach (name, content; ws.documents)
    {
        if (name.length == 0)
            continue;
        const bytes = cast(const(ubyte)[]) (content ~ "\0\0\0\0");
        global.fileManager.add(FileName(name), bytes[0 .. $ - 4]);
    }

    rootFilename = filename;
    Loc loc = Loc.singleFilename(FileName(filename).toChars());
    auto name = FileName.sansExt(FileName.name(filename));
    // An unsaved editor has no file name to name its module after, like `dmd -`
    if (!Identifier.isValidIdentifier(name) && !FileName.exists(filename))
        name = "__stdin";
    Module mod = new Module(loc, filename, Identifier.idPool(name), /*ddoc*/ true, false);

    if (!mod.read(loc))
        return;
    mod.importedFrom = mod;
    mod = mod.parse();
    if (!mod)
        return;
    m = mod;
    m.importedFrom = m;
    m.importAll(null);

    // Mirror the compile driver (main.d): each semantic pass is followed by its
    // runDeferredSemantic* drain, so symbols whose analysis was postponed
    // (forward references, circular imports) are resolved before the next pass
    // instead of being left half-analyzed.
    m.dsymbolSemantic(null);
    runDeferredSemantic();
    m.semantic2(null);
    runDeferredSemantic2();
    m.semantic3(null);
    runDeferredSemantic3();
}

/// Drop the last analysis and reset compiler globals so the next
/// analyzeModule call starts fresh.
void deinitializeModule(ref Workspace ws)
{
    ws.cache = Analysis.init;
    hookRefs = null;
    keywordHovers = null;
    failedCalls = null;
    memberAccesses = null;
    scopeRecords = null;
    Type.deinitialize();
    Type_init();
    Expression._init(); // its singletons have types from the previous Type_init
    Loc._init();
    Module.deinitialize();
    ClassDeclaration.deinitialize();
    FuncDeclaration.lastMain = null;
    global.fileManager = new FileManager();
    Dsymbol.deinitialize();
    EscapeState.reset();
    StructDeclaration.xerreq = null;
    StructDeclaration.xerrcmp = null;
    TemplateValueParameter.edummies = null;
    TemplateTypeParameter.tdummy = null;
    TemplateAliasParameter.sdummy = null;
    ctfeDeinitialize();

    // The previous analysis is now unreachable garbage, and lspMain disabled
    // automatic collections: collect it and hand the freed pages back to the
    // OS to keep the server's footprint flat across thousands of edits.
    import core.memory : GC;
    GC.collect();
    GC.minimize();
}
