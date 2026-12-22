/**
Implements dmd as a language server, following the Language Server Protocol (LSP)

Provides hover, go to definition, completion, signature help, references,
document symbols, document highlight, rename, diagnostics and semantic tokens.

See_Also: https://microsoft.github.io/language-server-protocol/
*/
module dmd.lsp.server;

import core.stdc.stdio;
import dmd.astenums;
import dmd.common.outbuffer;
import dmd.declaration;
import dmd.dsymbol;
import dmd.errors : ErrorSinkCompiler;
import dmd.errorsink;
import dmd.func;
import dmd.globals;
import dmd.hdrgen : parameterToChars;
import dmd.json : writeEscapeJSONString;
import dmd.location;
import dmd.lsp.analysis;
import dmd.lsp.features;
import dmd.lsp.protocol;
import dmd.mtype;
import dmd.root.json;
import dmd.root.string;

struct Lsp
{
    /// The open documents and the last analysis
    Workspace ws;

    /// Whether the client counts columns in UTF-16 code units rather than bytes
    bool utf16 = true;

    bool shutdownRequested;

    /// Other documents diagnostics were last published to, to clear them later
    string[] publishedUris;
}

/// Convert the client's column of `pos` in the document at `uri` to a byte column
private Position toBytePosition(ref Lsp lsp, string uri, Position pos)
{
    if (auto content = uriFilename(uri) in lsp.ws.documents)
        pos.character = byteColumn(lsp.utf16, *content, pos.line, pos.character);
    return pos;
}

/// Write an LSP Location JSON object pointing at s's declaration.
/// Returns: false (and writes nothing) when s has no usable location.
private bool writeLocation(ref OutBuffer buf, ref Lsp lsp, Dsymbol s)
{
    SourceLoc sl = SourceLoc(declarationLoc(s));
    if (sl.filename.length == 0 || sl.line == 0)
        return false;
    writeLocationAt(buf, lsp.utf16, sl, declarationLength(s));
    return true;
}

// ----------------------------------------------------------------------------
// Completion
// ----------------------------------------------------------------------------

/// LSP CompletionItemKind of `s`
private int completionKind(Dsymbol s)
{
    if (auto td = s.isTemplateDeclaration())
        return td.onemember ? completionKind(td.onemember) : 3;
    if (auto fd = s.isFuncDeclaration())
        return fd.isThis() ? 2 : 3;
    if (s.isInterfaceDeclaration())
        return 8;
    if (s.isClassDeclaration())
        return 7;
    if (s.isStructDeclaration())
        return 22;
    if (s.isEnumDeclaration())
        return 13;
    if (s.isEnumMember())
        return 20;
    if (auto vd = s.isVarDeclaration())
    {
        if (vd.storage_class & STC.manifest)
            return 21;
        return vd.isField() ? 5 : 6;
    }
    if (s.isModule() || s.isPackage() || s.isImport() || s.isTemplateMixin())
        return 9;
    if (auto ad = s.isAliasDeclaration())
        return ad.aliassym && ad.aliassym !is s ? completionKind(ad.aliassym) : 7;
    return 1;
}

/// Write `items` as comma-separated CompletionItem objects
private void writeCompletionItems(ref OutBuffer buf, Candidate[] items)
{
    foreach (i, c; items)
    {
        Dsymbol s = c.s;
        if (i)
            buf.writestring(",");
        buf.writestring(`{"label":"`);
        buf.writeEscapeJSONString(s.ident.toString());
        buf.printf(`","kind":%d,"sortText":"%02d`, completionKind(s), c.depth < 99 ? c.depth : 99);
        buf.writeEscapeJSONString(s.ident.toString());
        buf.writestring(`"`);
        const(char)* detail;
        if (auto td = s.isTemplateDeclaration())
            detail = td.toChars();
        else if (auto d = s.isDeclaration())
            detail = d.type ? d.type.toChars() : null;
        else if (s.isAggregateDeclaration() || s.isEnumDeclaration() || s.isModule() || s.isPackage())
            detail = s.kind();
        if (detail)
        {
            buf.writestring(`,"detail":"`);
            buf.writeEscapeJSONString(detail.toDString());
            buf.writestring(`"`);
        }
        if (s.isDeprecated())
            buf.writestring(`,"tags":[1]`);
        if (s.comment)
        {
            buf.writestring(`,"documentation":{"kind":"markdown","value":"`);
            buf.writeEscapeJSONString(s.comment.toDString());
            buf.writestring(`"}`);
        }
        buf.writestring(`}`);
    }
}

// ----------------------------------------------------------------------------
// Signature help
// ----------------------------------------------------------------------------

/// Write one SignatureInformation for `tf` called as `name`
private void writeSignature(ref OutBuffer buf, const(char)[] name, TypeFunction tf)
{
    const(char)[][] labels;
    foreach (i; 0 .. tf.parameterList.length)
        labels ~= parameterToChars(tf.parameterList[i], tf, false).toDString;

    buf.writestring(`{"label":"`);
    OutBuffer label;
    label.printf("%.*s(", cast(int)name.length, name.ptr);
    foreach (i, l; labels)
    {
        if (i)
            label.writestring(", ");
        label.writestring(l);
    }
    label.writestring(")");
    buf.writeEscapeJSONString(label.extractSlice);
    buf.writestring(`","parameters":[`);
    foreach (i, l; labels)
    {
        if (i)
            buf.writestring(",");
        buf.writestring(`{"label":"`);
        buf.writeEscapeJSONString(l);
        buf.writestring(`"}`);
    }
    buf.writestring(`]}`);
}

/// Write a SignatureHelp object
private void writeSignatureHelp(ref OutBuffer buf, SignatureHelp help)
{
    buf.writestring(`{"signatures":[`);
    bool first = true;
    foreach (f; help.overloads)
    {
        auto tf = f.type ? f.type.isTypeFunction() : null;
        if (!tf)
            continue;
        if (!first)
            buf.writestring(",");
        first = false;
        writeSignature(buf, help.name, tf);
    }
    buf.printf(`],"activeSignature":%d,"activeParameter":%d}`, help.activeSignature, help.activeParameter);
}

// ----------------------------------------------------------------------------
// Semantic tokens
// ----------------------------------------------------------------------------

/// Indices into the `tokenTypes` legend of the initialize response
enum SemanticTokenType : int
{
    type,
    namespace,
    class_,
    enum_,
    interface_,
    struct_,
    parameter,
    variable,
    property,
    enumMember,
    function_,
    method,
}

/// Bits of the `tokenModifiers` legend of the initialize response
enum SemanticTokenModifier : int
{
    declaration = 1 << 0,
    static_ = 1 << 1,
    deprecated_ = 1 << 2,
    readonly = 1 << 3,
    defaultLibrary = 1 << 4,
}

/// The token type for an occurrence of `s`, or -1
private int symbolTokenType(Dsymbol s)
{
    if (auto td = s.isTemplateDeclaration())
        return td.onemember ? symbolTokenType(td.onemember) : SemanticTokenType.function_;
    if (auto fd = s.isFuncDeclaration())
        return fd.isThis() ? SemanticTokenType.method : SemanticTokenType.function_;
    if (s.isEnumMember())
        return SemanticTokenType.enumMember;
    if (auto vd = s.isVarDeclaration())
    {
        if (vd.storage_class & STC.parameter)
            return SemanticTokenType.parameter;
        return vd.isField() ? SemanticTokenType.property : SemanticTokenType.variable;
    }
    if (s.isInterfaceDeclaration())
        return SemanticTokenType.interface_;
    if (s.isClassDeclaration())
        return SemanticTokenType.class_;
    if (s.isStructDeclaration())
        return SemanticTokenType.struct_;
    if (s.isEnumDeclaration())
        return SemanticTokenType.enum_;
    if (s.isModule() || s.isPackage() || s.isImport())
        return SemanticTokenType.namespace;
    if (s.isTemplateInstance())
        return SemanticTokenType.type;
    if (auto ad = s.isAliasDeclaration())
        return ad.aliassym && ad.aliassym !is s ? symbolTokenType(ad.aliassym) : SemanticTokenType.type;
    return -1;
}

/// The modifier bits for `s` used in the document `filename`, excluding `declaration`
private int symbolTokenModifiers(Dsymbol s, const(char)[] filename)
{
    int mods = 0;
    if (s.isDeprecated())
        mods |= SemanticTokenModifier.deprecated_;
    if (auto vd = s.isVarDeclaration())
    {
        if ((vd.storage_class & STC.manifest) || vd.isEnumMember()
            || (vd.type && (vd.type.isConst() || vd.type.isImmutable())))
            mods |= SemanticTokenModifier.readonly;
        if (vd.isStatic() && !vd.isField() && vd.parent && vd.parent.isAggregateDeclaration())
            mods |= SemanticTokenModifier.static_;
    }
    if (auto fd = s.isFuncDeclaration())
        if (fd.isStatic() && fd.parent && fd.parent.isAggregateDeclaration())
            mods |= SemanticTokenModifier.static_;
    SourceLoc sl = SourceLoc(s.loc);
    if (sl.line > 0 && sl.filename != filename)
        mods |= SemanticTokenModifier.defaultLibrary;
    return mods;
}

/// Write the semantic tokens of the document `filename`: one per occurrence,
/// overlaps dropped, delta-encoded, columns in the client's encoding
private void writeSemanticTokens(ref OutBuffer buf, ref Lsp lsp, const(char)[] filename)
{
    int prevLine = 1;
    int prevColumn = 0;
    int prevEnd = 0;
    bool first = true;
    foreach (ref t; sortedOccurrences(lsp.ws, filename))
    {
        const type = symbolTokenType(t.sym);
        if (type < 0 || (t.loc.line == prevLine && t.loc.column < prevEnd))
            continue;
        const column = clientColumn(lsp.utf16, t.loc, t.loc.column);
        const length = clientColumn(lsp.utf16, t.loc, t.loc.column + t.len) - column;
        const mods = symbolTokenModifiers(t.sym, filename) | (t.declaration ? SemanticTokenModifier.declaration : 0);
        if (!first)
            buf.writestring(",");
        buf.printf("%d,%d,%d,%d,%d", t.loc.line - prevLine, t.loc.line == prevLine ? column - prevColumn : column,
            length, type, mods);
        first = false;
        prevLine = t.loc.line;
        prevColumn = column;
        prevEnd = t.loc.column + t.len;
    }
}

// ----------------------------------------------------------------------------
// Document symbols
// ----------------------------------------------------------------------------

/// LSP SymbolKind values for the kinds documentSymbol emits.
private int documentSymbolKind(Dsymbol s)
{
    if (s.isCtorDeclaration())
        return 9;                          // Constructor
    if (auto fd = s.isFuncDeclaration())
        return fd.isThis() ? 6 : 12;       // Method : Function
    if (s.isInterfaceDeclaration())
        return 11;                         // Interface
    if (s.isClassDeclaration())
        return 5;                          // Class
    if (s.isStructDeclaration())
        return 23;                         // Struct
    if (s.isEnumDeclaration())
        return 10;                         // Enum
    if (s.isEnumMember())
        return 22;                         // EnumMember
    if (auto vd = s.isVarDeclaration())
        return vd.isField() ? 8 : 13;      // Field : Variable
    return 13;                             // Variable (fallback)
}

/// Write a comma-separated list of DocumentSymbol objects, with their members as `children`
private void writeDocumentSymbols(ref OutBuffer buf, ref Lsp lsp, DocumentSymbol[] symbols)
{
    foreach (i, ds; symbols)
    {
        Dsymbol s = ds.sym;
        if (i)
            buf.writestring(",");
        SourceLoc sl = SourceLoc(s.loc);
        const len = declarationLength(s);
        buf.writestring(`{"name":"`);
        buf.writeEscapeJSONString(writtenName(s));
        buf.printf(`","kind":%d,`, documentSymbolKind(s));
        if (s.isDeprecated())
            buf.writestring(`"tags":[1],`);

        SourceLoc end = sl;
        int endCol = sl.column + len;
        if (auto fd = s.isFuncDeclaration())
        {
            SourceLoc el = SourceLoc(fd.endloc);
            if (el.line > 0)
            {
                end = el;
                endCol = el.column + 1;
            }
        }
        buf.printf(`"range":{"start":{"line":%d,"character":%d},"end":{"line":%d,"character":%d}},`,
            sl.line - 1, clientColumn(lsp.utf16, sl, sl.column), end.line - 1, clientColumn(lsp.utf16, end, endCol));
        buf.writestring(`"selectionRange":`);
        writeRange(buf, lsp.utf16, sl, len);
        auto ad = s.isAggregateDeclaration();
        auto ed = s.isEnumDeclaration();
        if ((ad && ad.members) || (ed && ed.members))
        {
            buf.writestring(`,"children":[`);
            writeDocumentSymbols(buf, lsp, ds.children);
            buf.writestring(`]`);
        }
        buf.writestring(`}`);
    }
}

// ----------------------------------------------------------------------------
// Diagnostics
// ----------------------------------------------------------------------------

enum maxPayloadLength = 16 * 1024 * 1024;

private void sendMessage(ref OutBuffer buf)
{
    printf("Content-Length: %d\r\n\r\n", cast(int) buf.length);
    const data = buf.peekSlice();
    if (data.length)
        fwrite(data.ptr, 1, data.length, stdout);
    fflush(stdout);
}

private void writeDiagnostic(ref OutBuffer buf, ref Lsp lsp, ref Diagnostic d)
{
    buf.writestring(`{"range":`);
    if (d.loc.line > 0)
        writeRange(buf, lsp.utf16, d.loc, 1);
    else
        buf.writestring(`{"start":{"line":0,"character":0},"end":{"line":0,"character":1}}`);
    buf.printf(`,"severity":%d,"message":"`, d.severity);
    buf.writeEscapeJSONString(d.message);
    buf.writestring(`"`);
    if (d.deprecation)
        buf.writestring(`,"tags":[2]`);
    if (d.related.length)
    {
        buf.writestring(`,"relatedInformation":[`);
        foreach (i, r; d.related)
        {
            if (i)
                buf.writestring(",");
            buf.writestring(`{"location":{"uri":"`);
            writeFileUri(buf, r.loc.filename);
            buf.writestring(`","range":`);
            writeRange(buf, lsp.utf16, r.loc, 1);
            buf.writestring(`},"message":"`);
            buf.writeEscapeJSONString(r.message);
            buf.writestring(`"}`);
        }
        buf.writestring(`]`);
    }
    buf.writestring(`}`);
}

private void sendDiagnostics(ref Lsp lsp, string uri, Diagnostic[] diagnostics, bool delegate(ref Diagnostic) include)
{
    OutBuffer buf;
    buf.writestring(`{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{"uri":"`);
    buf.writeEscapeJSONString(uri);
    buf.writestring(`","diagnostics":[`);
    bool first = true;
    foreach (ref d; diagnostics)
    {
        if (!include(d))
            continue;
        if (!first)
            buf.writestring(",");
        first = false;
        writeDiagnostic(buf, lsp, d);
        if (buf.length > maxPayloadLength)
            break;
    }
    buf.writestring(`]}}`);
    sendMessage(buf);
}

/// Publish the diagnostics of analyzing `uri`; those in other files go to
/// their own URIs and are cleared again next time
private void publishDiagnostics(ref Lsp lsp, string uri)
{
    const rootFile = uriFilename(uri);
    analyzeModule(lsp.ws, rootFile);
    auto diagnostics = lsp.ws.eSink.diagnostics;

    bool isRoot(ref Diagnostic d)
    {
        return d.loc.line == 0 || d.loc.filename.length == 0 || sameFile(d.loc.filename, rootFile);
    }
    sendDiagnostics(lsp, uri, diagnostics, &isRoot);

    string[] published;
    foreach (ref d; diagnostics)
    {
        if (isRoot(d))
            continue;
        OutBuffer uriBuf;
        writeFileUri(uriBuf, d.loc.filename);
        string otherUri = uriBuf.extractSlice().idup;
        bool seen = false;
        foreach (u; published)
            if (u == otherUri)
                seen = true;
        if (seen)
            continue;
        published ~= otherUri;
        const(char)[] file = d.loc.filename;
        sendDiagnostics(lsp, otherUri, diagnostics, (ref Diagnostic x) => x.loc.line > 0 && x.loc.filename == file);
    }
    foreach (old; lsp.publishedUris)
    {
        bool still = false;
        foreach (u; published)
            if (u == old)
                still = true;
        if (!still && old != uri)
            sendDiagnostics(lsp, old, null, (ref Diagnostic x) => false);
    }
    lsp.publishedUris = published;
}

// ----------------------------------------------------------------------------
// Messages
// ----------------------------------------------------------------------------

int lspMain()
{
    import core.stdc.stdlib : atoi;

    // Almost all memory is the live analysis, so automatic collections would
    // mark it and free little; deinitializeModule collects instead.
    import core.memory : GC;
    GC.disable();

    Lsp lsp;
    lsp.ws.eSink = new ErrorSinkLsp();
    if (auto sink = cast(ErrorSinkCompiler) global.errorSink)
        lsp.ws.eSink.useDeprecated = sink.useDeprecated;
    scope jsonSink = new ErrorSinkNull();

    version (CRuntime_Microsoft)
    {
        // Framing uses \r\n and byte counts, so no newline translation
        import core.stdc.stdio : _setmode, _O_BINARY, fileno;
        _setmode(fileno(stdin), _O_BINARY);
        _setmode(fileno(stdout), _O_BINARY);
    }

    char[] buffer = new char[16 * 1024];

    while (!feof(stdin))
    {
        int contentLength = 0;
        while (fgets(buffer.ptr, cast(int) buffer.length, stdin))
        {
            enum cl = "Content-Length:";
            auto line = buffer.ptr.toDString();
            if (line.startsWith(cl))
                contentLength = atoi(buffer.ptr + cl.length);

            if (line.startsWith("\r\n"))
                break; // end of header
        }

        if (contentLength <= 0)
        {
            if (ferror(stdin))
                return 1;
            continue;
        }

        if (contentLength > maxPayloadLength)
        {
            fprintf(stderr, "[!] Content-Length %d exceeds the payload limit, aborting\n", contentLength);
            return 1;
        }

        // Fill buffer up to contentLength
        if (contentLength > buffer.length)
            buffer.length = contentLength;
        char[] json = buffer[0 .. contentLength];
        size_t totalRead = 0;
        while (totalRead < json.length)
        {
            size_t n = fread(json.ptr + totalRead, char.sizeof, json.length - totalRead, stdin);
            if (n == 0)
            {
                if (ferror(stdin))
                {
                    import core.stdc.errno;
                    fprintf(stderr, "[!] read error, errno = %d\n", errno);
                    return errno;
                }
                break; // EOF mid-message
            }
            totalRead += n;
        }

        if (totalRead < json.length)
        {
            fprintf(stderr, "[!] truncated message: got %d of %d bytes\n",
                cast(int) totalRead, cast(int) json.length);
            return 1;
        }

        enum maxEcho = 4 * 1024;
        fprintf(stderr, "[!] Content = %.*s\n",
            cast(int) utf8Trim(json, maxEcho), json.ptr);
        JsonRpc result;
        jsonParse(result, json, jsonSink);
        if (result.method.length == 0)
            continue;
        fprintf(stderr, "[!] Responding to %.*s\n", cast(int) result.method.length, result.method.ptr);
        if (result.method == "exit")
            return lsp.shutdownRequested ? 0 : 1;
        lspRespond(lsp, result);
    }
    return 0;
}

/// Handle a notification: returns false when the method is unknown
private bool handleNotification(ref Lsp lsp, ref JsonRpc msg)
{
    auto params = &msg.params;
    const filename = uriFilename(params.textDocument.uri);
    switch (msg.method)
    {
    case "initialized":
        // Imported files can change outside the editor
        OutBuffer buf;
        buf.writestring(`{"jsonrpc":"2.0","id":"watch","method":"client/registerCapability","params":{"registrations":[`
            ~ `{"id":"watch","method":"workspace/didChangeWatchedFiles","registerOptions":{"watchers":[{"globPattern":"**/*.{d,di}"}]}}]}}`);
        sendMessage(buf);
        return true;
    case "$/cancelRequest", "$/setTrace", "workspace/didChangeConfiguration":
        return true;
    case "workspace/didChangeWatchedFiles":
        deinitializeModule(lsp.ws);
        return true;
    case "textDocument/didOpen":
        lsp.ws.documents[filename] = params.textDocument.text;
        publishDiagnostics(lsp, params.textDocument.uri);
        return true;
    case "textDocument/didChange":
        string content;
        if (auto p = filename in lsp.ws.documents)
            content = *p;
        lsp.ws.documents[filename] = applyContentChanges(lsp.utf16, content, params.contentChanges);
        publishDiagnostics(lsp, params.textDocument.uri);
        return true;
    case "textDocument/didClose":
        lsp.ws.documents.remove(filename);
        deinitializeModule(lsp.ws);
        return true;
    case "textDocument/didSave":
        deinitializeModule(lsp.ws);
        return true;
    default:
        return false;
    }
}

void lspRespond(ref Lsp lsp, JsonRpc msg)
{
    if (msg.id < 0)
    {
        if (!handleNotification(lsp, msg))
            fprintf(stderr, "[!] unknown notification %.*s\n", msg.method.fTuple.expand);
        return;
    }

    OutBuffer buf;
    string error;
    int errorCode = -32803;
    auto params = msg.params;
    const uri = params.textDocument.uri;
    const filename = uriFilename(uri);
    SourceLoc cursor;
    if (msg.method != "initialize")
        cursor = toSourceLoc(uri, toBytePosition(lsp, uri, params.position));

    switch (msg.method)
    {
    case "initialize":
        lsp.utf16 = true;
        foreach (enc; params.capabilities.general.positionEncodings)
            if (enc == "utf-8")
                lsp.utf16 = false;
        // The semanticTokens legend must match SemanticTokenType / SemanticTokenModifier
        buf.printf(`{"capabilities":{
            "positionEncoding":"%s",
            "definitionProvider":true,
            "hoverProvider":true,
            "completionProvider":{"triggerCharacters":["."]},
            "signatureHelpProvider":{"triggerCharacters":["(",","]},
            "documentSymbolProvider":true,
            "referencesProvider":true,
            "documentHighlightProvider":true,
            "renameProvider":true,
            "semanticTokensProvider":{"legend":{"tokenTypes":["type","namespace","class","enum","interface","struct","parameter","variable","property","enumMember","function","method"],"tokenModifiers":["declaration","static","deprecated","readonly","defaultLibrary"]},"full":true},
            "textDocumentSync":1
            }}`, lsp.utf16 ? "utf-16".ptr : "utf-8".ptr);
        break;
    case "shutdown":
        lsp.shutdownRequested = true;
        buf.writestring("null");
        break;
    case "textDocument/definition":
        Dsymbol target = symbolAt(lsp.ws, cursor);
        if (!target || !writeLocation(buf, lsp, target))
            buf.writestring("null");
        break;
    case "textDocument/hover":
        Dsymbol target = symbolAt(lsp.ws, cursor);
        string text = target ? hoverText(target) : typeHoverAt(lsp.ws, cursor);
        if (!text)
        {
            buf.writestring("null");
            break;
        }
        buf.writestring(`{"contents":{"kind":"markdown","value":"`);
        buf.writeEscapeJSONString(text);
        buf.writestring(`"}}`);
        break;
    case "textDocument/completion":
        buf.writestring(`{"isIncomplete":false,"items":[`);
        writeCompletionItems(buf, completions(lsp.ws, cursor));
        buf.writestring(`]}`);
        break;
    case "textDocument/signatureHelp":
        writeSignatureHelp(buf, signatureHelp(lsp.ws, cursor));
        break;
    case "textDocument/semanticTokens/full":
        buf.writestring(`{"data":[`);
        writeSemanticTokens(buf, lsp, filename);
        buf.writestring(`]}`);
        break;
    case "textDocument/documentSymbol":
        buf.writestring(`[`);
        writeDocumentSymbols(buf, lsp, documentSymbols(lsp.ws, filename));
        buf.writestring(`]`);
        break;
    case "textDocument/references":
        Dsymbol target;
        buf.writestring(`[`);
        foreach (i, r; findReferences(lsp.ws, cursor, target))
        {
            if (i)
                buf.writestring(",");
            writeLocationAt(buf, lsp.utf16, r.loc, r.len);
        }
        buf.writestring(`]`);
        break;
    case "textDocument/documentHighlight":
        Dsymbol target;
        buf.writestring(`[`);
        bool first = true;
        foreach (r; findReferences(lsp.ws, cursor, target))
        {
            if (!sameFile(r.loc.filename, filename))
                continue;
            if (!first)
                buf.writestring(",");
            first = false;
            buf.writestring(`{"range":`);
            writeRange(buf, lsp.utf16, r.loc, r.len);
            buf.writestring(`,"kind":1}`);
        }
        buf.writestring(`]`);
        break;
    case "textDocument/rename":
        if (params.newName.length == 0)
        {
            error = "no new name given";
            break;
        }
        Dsymbol target;
        auto refs = findReferences(lsp.ws, cursor, target);
        error = renameError(target, filename);
        if (error.length)
            break;
        buf.writestring(`{"changes":{"`);
        buf.writeEscapeJSONString(uri);
        buf.writestring(`":[`);
        foreach (i, r; refs)
        {
            if (i)
                buf.writestring(",");
            buf.writestring(`{"range":`);
            writeRange(buf, lsp.utf16, r.loc, r.len);
            buf.writestring(`,"newText":"`);
            buf.writeEscapeJSONString(params.newName);
            buf.writestring(`"}`);
        }
        buf.writestring(`]}}`);
        break;
    default:
        fprintf(stderr, "[!] unknown method %.*s\n", msg.method.fTuple.expand);
        error = "method not found: " ~ msg.method;
        errorCode = -32601;
        break;
    }

    OutBuffer response;
    if (error.length)
    {
        response.printf(`{"jsonrpc":"2.0","id":%d,"error":{"code":%d,"message":"`, msg.id, errorCode);
        response.writeEscapeJSONString(error);
        response.writestring(`"}}`);
    }
    else
    {
        response.printf(`{"jsonrpc":"2.0","id":%d,"result":`, msg.id);
        response.write(buf.peekSlice());
        response.writestring(`}`);
    }
    if (response.length > maxPayloadLength)
    {
        fprintf(stderr, "[!] response of %d bytes exceeds the payload limit, replaced by null\n",
            cast(int) response.length);
        response.reset();
        response.printf(`{"jsonrpc":"2.0","id":%d,"result":null}`, msg.id);
    }
    sendMessage(response);
}
