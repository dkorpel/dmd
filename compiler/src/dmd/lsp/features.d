/**
Editor features on an analyzed module: hover, go to definition, completion,
signature help, references, rename, document symbols and semantic highlighting

Positions are compiler `SourceLoc`s (1-based lines, 1-based byte columns), so
these work without a language server, e.g. with dmd as a library.
*/
module dmd.lsp.features;

import dmd.aggregate;
import dmd.arraytypes;
import dmd.astenums;
import dmd.attrib;
import dmd.common.outbuffer;
import dmd.dcast : implicitConvTo;
import dmd.dclass;
import dmd.declaration;
import dmd.denum;
import dmd.dmodule;
import dmd.dsymbol;
import dmd.dsymbolsem;
import dmd.dtemplate;
import dmd.expression;
import dmd.func;
import dmd.hdrgen : HdrGenState, toCBuffer;
import dmd.id;
import dmd.identifier;
import dmd.location;
import dmd.lsp.analysis;
import dmd.mtype;
import dmd.root.string;
import dmd.typesem : isUnsigned, toBasetype;

/// The symbol whose name is at `cursor`, or null
Dsymbol symbolAt(Occurrence[] occurrences, SourceLoc cursor)
{
    foreach (o; occurrences)
        if (o.loc.line == cursor.line && cursor.column >= o.loc.column && cursor.column <= o.loc.column + o.len)
            return o.sym;
    return null;
}

/// The symbol whose name is at `cursor` in the document `cursor.filename`, or null
Dsymbol symbolAt(ref Workspace ws, SourceLoc cursor)
{
    Module m = analyzeModule(ws, cursor.filename);
    if (!m)
        return null;
    return symbolAt(collectOccurrences(ws, m).occurrences, cursor);
}

/// Markdown with the type or value of the `auto`, `typeof` or `__traits`
/// at `cursor`, or null
string typeHoverAt(ref Workspace ws, SourceLoc cursor)
{
    Module m = analyzeModule(ws, cursor.filename);
    if (!m)
        return null;
    foreach (h; collectOccurrences(ws, m).typeHovers)
    {
        if (h.loc.line != cursor.line || cursor.column < h.loc.column || cursor.column > h.loc.column + h.len)
            continue;
        Type t = h.exp && h.exp.isTypeExp() ? h.exp.type : h.type;
        return ("```d\n" ~ (t ? t.toChars() : h.exp.toChars()).toDString ~ "\n```").idup;
    }
    return null;
}

// ----------------------------------------------------------------------------
// Hover
// ----------------------------------------------------------------------------

/// The template `s` is the eponymous member or an instance member of, if any
private TemplateDeclaration templateOf(Dsymbol s)
{
    if (!s.parent || isTemplateParameter(s))
        return null;
    if (auto ti = s.parent.isTemplateInstance())
        return ti.tempdecl ? ti.tempdecl.isTemplateDeclaration() : null;
    if (auto td = s.parent.isTemplateDeclaration())
        return td.onemember is s ? td : null;
    return null;
}

/// Whether `s` is the symbol a template instance declares for a template parameter
private bool isTemplateParameter(Dsymbol s)
{
    auto d = s.isDeclaration();
    return d && (d.storage_class & STC.templateparameter);
}

/// The value of `s` if it's a member of a named enum, or null
private Expression enumValue(Dsymbol s)
{
    auto em = s.isEnumMember();
    if (!em || em.ed.isAnonymous() || !em.value() || !em.value().type)
        return null;
    return em.value();
}

/// Markdown with the declaration of `s` in a D code block, followed by its ddoc comment
string hoverText(Dsymbol s)
{
    if (auto td = templateOf(s))
        s = td;
    OutBuffer hover;
    hover.writestring("```d\n");
    auto ad = s.isAliasDeclaration();
    Dsymbol target = ad ? ad.aliassym : null;
    if (auto td = s.isTemplateDeclaration())
        hover.writestring(td.toChars());
    else if (target && target.ident && !target.isFuncLiteralDeclaration())
        hover.printf("alias %s = %s", ad.ident.toChars(), target.toPrettyChars()); // hdrgen drops the qualification
    else if (auto ed = s.isEnumDeclaration())
    {
        hover.printf("enum %s", ed.toChars());
        if (ed.memtype && !ed.memtype.isTypeError())
            hover.printf(" : %s", ed.memtype.toChars());
    }
    else if (Expression v = enumValue(s))
    {
        hover.printf("%s.%s = ", s.isEnumMember().ed.toChars(), s.toChars());
        // hdrgen prints an integer of an enum type as the member's name
        Type tb = v.type.toBasetype();
        if (!v.isIntegerExp())
            hover.writestring(v.toChars());
        else if (tb.ty == Tbool || tb.ty.isSomeChar())
            hover.writestring(new IntegerExp(v.loc, v.isIntegerExp().getInteger(), tb).toChars());
        else
            hover.printf(tb.isUnsigned() ? "%llu" : "%lld", v.isIntegerExp().getInteger());
    }
    else if (s.isDeclaration())
    {
        HdrGenState hgs;
        hgs.hdrgen = true;
        hgs.insideAggregate = 1;
        toCBuffer(s, hover, hgs);
        while (hover.length && (hover[hover.length - 1] == '\n' || hover[hover.length - 1] == '\r' || hover[hover.length - 1] == ';'))
            hover.setsize(hover.length - 1);
    }
    else
        hover.printf("%s %s", s.kind(), s.toChars());
    hover.writestring("\n```");
    if (s.comment)
    {
        hover.writestring("\n\n");
        hover.writestring(s.comment.toDString());
    }
    return hover.extractSlice().idup;
}

// ----------------------------------------------------------------------------
// Completion
// ----------------------------------------------------------------------------

/// A completion candidate and how many scopes out it was found
struct Candidate
{
    Dsymbol s;
    int depth;
}

/// Keeps the first symbol seen for each name, so inner scopes shadow outer ones
private struct CandidateSet
{
    Candidate[] items;
    bool[Identifier] seen;
    SourceLoc cursor;

    void add(Dsymbol s, int depth)
    {
        if (!s || !isUserNamed(s) || s.isCtorDeclaration() || s.ident == Id.This)
            return;
        if (auto vd = s.isVarDeclaration())
        {
            if (vd.parent && vd.parent.isFuncDeclaration() && cursor.line)
            {
                SourceLoc sl = SourceLoc(vd.loc);
                if (sl.filename == cursor.filename && (sl.line > cursor.line || (sl.line == cursor.line && sl.column > cursor.column)))
                    return;
            }
        }
        if (s.ident in seen)
            return;
        seen[s.ident] = true;
        items ~= Candidate(s, depth);
    }
}

/// Whether a member of another module can be named from outside it; `_`-prefixed names are library internals
private bool visibleFromOutside(Dsymbol s)
{
    if (s.ident && s.ident.toString().startsWith("_"))
        return false;
    const kind = s.visible().kind;
    return kind != Visibility.Kind.private_ && kind != Visibility.Kind.undefined;
}

/// Add the symbols declared directly in `sds` and, for aggregates, in its bases
private void addScopeMembers(ScopeDsymbol sds, ref CandidateSet set, int depth, bool fromOutside)
{
    if (sds.symtab)
    {
        foreach (kv; sds.symtab.tab.asRange)
            if (!fromOutside || visibleFromOutside(kv.value))
                set.add(kv.value, depth);
    }
    if (auto cd = sds.isClassDeclaration())
    {
        if (cd.baseClass)
            addScopeMembers(cd.baseClass, set, depth + 1, fromOutside);
        foreach (b; cd.interfaces)
            if (b.sym)
                addScopeMembers(b.sym, set, depth + 1, fromOutside);
    }
    if (auto ws = sds.isWithScopeSymbol())
        if (ws.withstate && ws.withstate.exp)
            addTypeMembers(ws.withstate.exp.type, set, depth);
}

/// Add the members of aggregate or enum type `t`
private void addTypeMembers(Type t, ref CandidateSet set, int depth)
{
    if (!t)
        return;
    if (auto te = t.isTypeEnum())
    {
        if (te.sym.members)
            foreach (s; *te.sym.members)
                if (s.isEnumMember())
                    set.add(s, depth);
        return;
    }
    if (auto agg = typeSymbolOf(t) ? typeSymbolOf(t).isAggregateDeclaration() : null)
        addScopeMembers(agg, set, depth, false);
}

/// Add the members of the modules `sds` imports, and transitively of their public imports
private void addImportedScopes(ScopeDsymbol sds, ref CandidateSet set, int depth, ref bool[Dsymbol] visited, bool publicOnly)
{
    if (!sds.importedScopes)
        return;
    foreach (i, ss; *sds.importedScopes)
    {
        if (publicOnly && sds.visibilities[i] < Visibility.Kind.public_)
            continue;
        auto imported = ss.isScopeDsymbol();
        if (!imported || imported in visited)
            continue;
        visited[imported] = true;
        addScopeMembers(imported, set, depth, true);
        addImportedScopes(imported, set, depth + 1, visited, true);
    }
}

/// The recorded scope chain in effect at `cursor`, innermost first, or null
private ScopeDsymbol[] scopeChainAt(SourceLoc cursor)
{
    static bool before(SourceLoc a, SourceLoc b)
    {
        return a.line < b.line || (a.line == b.line && a.column <= b.column);
    }
    ScopeRecord* best;
    foreach (ref r; scopeRecords)
    {
        if (!before(r.loc, cursor) || !before(cursor, r.endloc))
            continue;
        if (!best || before(best.loc, r.loc))
            best = &r;
    }
    return best ? best.chain : null;
}

/// Add everything visible at the cursor: the scope chain's symbols, then their imports
private void addScopeCandidates(Module m, SourceLoc cursor, ref CandidateSet set)
{
    ScopeDsymbol[] chain = scopeChainAt(cursor);
    if (chain.length == 0)
        chain = [m];
    foreach (i, sds; chain)
        addScopeMembers(sds, set, cast(int) i, false);
    bool[Dsymbol] visited;
    foreach (i, sds; chain)
        addImportedScopes(sds, set, cast(int) (chain.length + i), visited, false);
}

/// The member access whose identifier, or for an incomplete `e.` the spot after the dot, is at the cursor
private MemberAccess* memberAccessAt(SourceLoc cursor)
{
    foreach (ref ma; memberAccesses)
    {
        if (ma.ident == Id.empty)
        {
            if (ma.loc.line == cursor.line && cursor.column > ma.loc.column)
                return &ma;
            continue;
        }
        if (ma.identLoc.line != cursor.line)
            continue;
        const endCol = ma.identLoc.column + ma.ident.toString().length;
        if (cursor.column >= ma.identLoc.column && cursor.column <= endCol)
            return &ma;
    }
    return null;
}

/// Add module-level functions visible at the cursor whose first parameter accepts `baseType`
private void addUfcsCandidates(Module m, SourceLoc cursor, Type baseType, ref CandidateSet set)
{
    if (!baseType || baseType.ty == Terror)
        return;
    CandidateSet all;
    all.cursor = cursor;
    addScopeCandidates(m, cursor, all);
    foreach (c; all.items)
    {
        auto fd = c.s.isFuncDeclaration();
        if (!fd || fd.isThis() || !fd.parent || !fd.parent.isModule())
            continue;
        for (FuncDeclaration f = fd; f; f = f.overnext ? f.overnext.isFuncDeclaration() : null)
        {
            auto tf = f.type ? f.type.isTypeFunction() : null;
            if (!tf || tf.parameterList.length == 0)
                continue;
            auto pt = tf.parameterList[0].type;
            if (pt && implicitConvTo(baseType, pt) != MATCH.nomatch)
            {
                set.add(fd, c.depth);
                break;
            }
        }
    }
}

/// Add the members reachable through `ma.e1.`
private void addMemberCandidates(Module m, SourceLoc cursor, ref MemberAccess ma, ref CandidateSet set)
{
    Expression e1 = ma.e1;
    if (auto se = e1.isScopeExp())
    {
        const outside = se.sds.isModule() || se.sds.isPackage();
        addScopeMembers(se.sds, set, 0, outside);
        bool[Dsymbol] visited;
        if (outside)
            addImportedScopes(se.sds, set, 1, visited, true);
        return;
    }
    if (auto te = e1.isTypeExp())
        return addTypeMembers(te.type, set, 0);
    if (!e1.type)
        return;
    addTypeMembers(e1.type, set, 0);
    addUfcsCandidates(m, cursor, e1.type, set);
}

/// The completions at `cursor`: the members of the expression before a `.`
/// plus UFCS-callable functions, or everything in scope otherwise
Candidate[] completions(ref Workspace ws, SourceLoc cursor)
{
    Module m = analyzeModule(ws, cursor.filename);
    if (!m)
        return null;
    CandidateSet set;
    set.cursor = cursor;
    if (auto ma = memberAccessAt(cursor))
        addMemberCandidates(m, cursor, *ma, set);
    else
        addScopeCandidates(m, cursor, set);
    return set.items;
}

// ----------------------------------------------------------------------------
// Signature help
// ----------------------------------------------------------------------------

/// The call at a cursor: the overloads of its callee and where the cursor is in them
struct SignatureHelp
{
    FuncDeclaration[] overloads; /// empty when the cursor is not in a call
    const(char)[] name;          /// what the callee is called as
    int activeSignature;         /// index in `overloads` of the first with enough parameters
    int activeParameter;
}

/// The overload set `fd` belongs to
private FuncDeclaration[] overloadsOf(FuncDeclaration fd)
{
    Dsymbol start = fd;
    if (auto p = fd.parent ? fd.parent.isScopeDsymbol() : null)
        if (p.symtab)
            if (auto s = p.symtab.lookup(fd.ident))
                start = s;
    FuncDeclaration[] overloads;
    for (Dsymbol s = start; s;)
    {
        auto f = s.isFuncDeclaration();
        if (!f)
            break;
        overloads ~= f;
        s = f.overnext;
    }
    return overloads.length ? overloads : [fd];
}

/// The innermost resolved call starting at or before `cursor` on its line;
/// the active parameter is the last argument starting at or before the cursor
SignatureHelp signatureHelp(ref Workspace ws, SourceLoc cursor)
{
    static bool before(SourceLoc a, SourceLoc b)
    {
        return a.line < b.line || (a.line == b.line && a.column < b.column);
    }
    FailedCall[] candidates;
    if (Module m = analyzeModule(ws, cursor.filename))
    {
        foreach (ce; collectOccurrences(ws, m).calls)
            candidates ~= FailedCall(ce, ce.f);
        candidates ~= failedCalls;
    }
    // A call ended before the cursor when an enclosing call has an argument
    // starting between them
    bool ended(CallExp ce)
    {
        SourceLoc sl = SourceLoc(ce.loc);
        foreach (outer; candidates)
        {
            if (!outer.call.arguments || !before(SourceLoc(outer.call.loc), sl))
                continue;
            foreach (arg; *outer.call.arguments)
            {
                SourceLoc al = SourceLoc(arg.loc);
                if (al.line && before(sl, al) && !before(cursor, al))
                    return true;
            }
        }
        return false;
    }
    CallExp call;
    FuncDeclaration callee;
    foreach (c; candidates)
    {
        SourceLoc sl = SourceLoc(c.call.loc);
        if (!c.callee || sl.filename != rootFilename || sl.line != cursor.line || sl.column >= cursor.column)
            continue;
        if (call && SourceLoc(call.loc).column >= sl.column)
            continue;
        if (ended(c.call))
            continue;
        call = c.call;
        callee = c.callee;
    }

    SignatureHelp result;
    if (call)
    {
        result.overloads = overloadsOf(callee);
        result.name = callee.ident.toString();
        if (auto ctor = callee.isCtorDeclaration())
            if (auto ad = ctor.isMember())
                result.name = ad.ident.toString();
        SourceLoc paren = SourceLoc(call.loc);
        int typed;
        if (call.arguments)
        {
            foreach (arg; *call.arguments)
            {
                SourceLoc al = SourceLoc(arg.loc);
                if (al.line == 0)
                    continue;
                if (before(al, paren))
                    result.activeParameter++;
                else if (!before(cursor, al))
                    typed++;
            }
        }
        if (typed)
            result.activeParameter += typed - 1;
    }

    foreach (i, f; result.overloads)
    {
        auto tf = f.type ? f.type.isTypeFunction() : null;
        if (tf && tf.parameterList.length > result.activeParameter)
        {
            result.activeSignature = cast(int) i;
            break;
        }
    }
    return result;
}

// ----------------------------------------------------------------------------
// Semantic highlighting
// ----------------------------------------------------------------------------

/// Stable merge sort of `a` by position, using `tmp` (same length) as scratch
private void sortByPosition(Occurrence[] a, Occurrence[] tmp)
{
    if (a.length < 2)
        return;
    const mid = a.length / 2;
    sortByPosition(a[0 .. mid], tmp[0 .. mid]);
    sortByPosition(a[mid .. $], tmp[mid .. $]);
    tmp[] = a[];
    size_t i = 0, j = mid;
    foreach (ref o; a)
    {
        const takeRight = i == mid || (j < a.length && (tmp[j].loc.line < tmp[i].loc.line
            || (tmp[j].loc.line == tmp[i].loc.line && tmp[j].loc.column < tmp[i].loc.column)));
        o = takeRight ? tmp[j++] : tmp[i++];
    }
}

/// Every occurrence of a symbol in the document `filename`, sorted by position
Occurrence[] sortedOccurrences(ref Workspace ws, const(char)[] filename)
{
    Module m = analyzeModule(ws, filename);
    if (!m)
        return null;
    auto result = collectOccurrences(ws, m).occurrences.dup;
    sortByPosition(result, new Occurrence[result.length]);
    return result;
}

// ----------------------------------------------------------------------------
// Document symbols
// ----------------------------------------------------------------------------

/// A declaration in the document outline, with the members of an aggregate or enum
struct DocumentSymbol
{
    Dsymbol sym;
    DocumentSymbol[] children;
}

/// Add the named functions, aggregates, enums and variables in `members`
private void addDocumentSymbols(ref Dsymbols members, ref DocumentSymbol[] result)
{
    foreach (s; members)
    {
        if (auto ad = s.isAttribDeclaration())
        {
            if (auto d = ad.include(null))
                addDocumentSymbols(*d, result);
            continue;
        }
        if (!s.isFuncDeclaration() && !s.isAggregateDeclaration()
            && !s.isEnumDeclaration() && !s.isVarDeclaration())
            continue;
        if (!isUserNamed(s))
            continue;
        SourceLoc sl = SourceLoc(s.loc);
        if (sl.filename.length == 0 || sl.line == 0)
            continue;
        DocumentSymbol ds = DocumentSymbol(s);
        Dsymbols* children = null;
        if (auto ad = s.isAggregateDeclaration())
            children = ad.members;
        else if (auto ed = s.isEnumDeclaration())
            children = ed.members;
        if (children)
            addDocumentSymbols(*children, ds.children);
        result ~= ds;
    }
}

/// The outline of the document `filename`
DocumentSymbol[] documentSymbols(ref Workspace ws, const(char)[] filename)
{
    Module m = analyzeModule(ws, filename);
    DocumentSymbol[] result;
    if (m && m.members)
        addDocumentSymbols(*m.members, result);
    return result;
}

// ----------------------------------------------------------------------------
// References and rename
// ----------------------------------------------------------------------------

/// What occurrences are compared by: a constructor stands for its aggregate,
/// a template's eponymous and instance members for the template
private Dsymbol referenceTarget(Dsymbol s)
{
    if (auto ctor = s.isCtorDeclaration())
        if (auto ad = ctor.isMember())
            return ad;
    if (auto td = templateOf(s))
        return td;
    return s;
}

/// Whether occurrences of `a` and `b` refer to the same thing
private bool sameTarget(Dsymbol a, Dsymbol b)
{
    // Each instance declares its own symbol for a template parameter
    if (isTemplateParameter(a) && isTemplateParameter(b))
        return a.ident is b.ident && a.loc == b.loc;
    return referenceTarget(a) is referenceTarget(b);
}

/// The symbol at `cursor` as `target`, and its declaration plus every
/// occurrence of it in the document `cursor.filename`
Occurrence[] findReferences(ref Workspace ws, SourceLoc cursor, out Dsymbol target)
{
    Module m = analyzeModule(ws, cursor.filename);
    if (!m)
        return null;
    auto occurrences = collectOccurrences(ws, m).occurrences;
    target = symbolAt(occurrences, cursor);
    if (!target || !target.ident)
        return null;
    Occurrence[] refs;
    SourceLoc dl = SourceLoc(declarationLoc(target));
    if (dl.line)
        refs ~= Occurrence(dl, declarationLength(target), target, true);
    foreach (o; occurrences)
    {
        if (!sameTarget(o.sym, target))
            continue;
        bool seen = false;
        foreach (r; refs)
            if (r.loc == o.loc)
                seen = true;
        if (!seen)
            refs ~= o;
    }
    return refs;
}

/// Whether every use of `s` must be in the file declaring it: locals,
/// parameters, nested functions, and private symbols
private bool renameStaysInFile(Dsymbol s)
{
    for (Dsymbol p = s.parent; p; p = p.parent)
    {
        if (p.isFuncDeclaration())
            return true;
        if (p.isModule())
            break;
    }
    if (s.visible().kind == Visibility.Kind.private_)
        return true;
    for (Dsymbol p = s.parent; p; p = p.parent)
    {
        if (p.isModule())
            break;
        if (p.visible().kind == Visibility.Kind.private_)
            return true;
    }
    return false;
}

/// Why renaming `target` by editing its references in `filename` would be incomplete,
/// or null when it can be done
string renameError(Dsymbol target, const(char)[] filename)
{
    if (!target)
        return "no renamable symbol at the cursor";
    if (!sameFile(SourceLoc(target.loc).filename, filename))
        return "cannot rename a symbol declared in another file";
    if (!renameStaysInFile(target))
        return "cannot rename a symbol that may be used from other files";
    if (target.isCtorDeclaration())
        return "cannot rename a constructor";
    return null;
}
