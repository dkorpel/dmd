/**
Language Server Protocol messages, URIs and position encoding

See_Also: https://microsoft.github.io/language-server-protocol/
*/
module dmd.lsp.protocol;

import dmd.common.outbuffer;
import dmd.location;
import dmd.root.filename;
import dmd.root.json : hexValue;
import dmd.root.string;

// struct and field names match JsonRPC / LSP protocol
struct JsonRpc
{
    int id = -1;
    string method;
    Params params;
}

struct Params
{
    Uri textDocument;
    Position position;
    ContentChange[] contentChanges; // textDocument/didChange
    Capabilities capabilities; // initialize
    string newName; // textDocument/rename
}

struct Capabilities
{
    General general;
}

struct General
{
    string[] positionEncodings;
}

struct Uri
{
    string uri;
    string text; // populated in textDocument/didOpen
}

struct ContentChange
{
    Range range = Range(Position(-1, -1), Position(-1, -1));
    string text;
}

struct Position
{
    int line;
    int character;
}

struct Range
{
    Position start;
    Position end;
}

/// The cursor at 0-based, byte column `position` in the document at `uri`
SourceLoc toSourceLoc(string uri, Position position)
{
    SourceLoc result;
    result.filename = uriFilename(uri);
    result.line = position.line + 1;
    result.column = position.character + 1;
    return result;
}

/// The file system path of a `file://` URI, with percent-escapes decoded.
/// Returns: for other schemes (an unsaved editor), the URI with the .d extension
/// a module's file name needs, see writeFileUri.
string uriFilename(string uri)
{
    if (!uri.startsWith("file://"))
        return uri ~ ".d";
    auto path = uri["file://".length .. $];
    char[] result;
    result.reserve(path.length);
    for (size_t i = 0; i < path.length; i++)
    {
        if (path[i] == '%' && i + 2 < path.length && hexValue(path[i + 1]) >= 0 && hexValue(path[i + 2]) >= 0)
        {
            result ~= cast(char)(hexValue(path[i + 1]) * 16 + hexValue(path[i + 2]));
            i += 2;
        }
        else
            result ~= path[i];
    }
    version (Windows)
    {
        // The form the compiler builds from -I paths, so an open document is found by imports
        if (result.length >= 3 && result[0] == '/' && result[2] == ':')
            result = result[1 .. $];
        if (result.length >= 2 && result[1] == ':' && result[0] >= 'a' && result[0] <= 'z')
            result[0] -= 'a' - 'A';
        foreach (ref c; result)
            if (c == '/')
                c = '\\';
    }
    return cast(string) result;
}

/// Whether `name` starts with a URI scheme; a Windows drive letter is too short for one
private bool isUri(const(char)[] name)
{
    size_t i = 0;
    while (i < name.length && ((name[i] | 0x20) >= 'a' && (name[i] | 0x20) <= 'z'
        || name[i] >= '0' && name[i] <= '9' || name[i] == '+' || name[i] == '-' || name[i] == '.'))
        i++;
    return i >= 2 && i < name.length && name[i] == ':';
}

/// Write `filename` as a `file://` URI, or the URI that uriFilename made it from.
/// A relative filename (a module found via a relative -I path) is made absolute:
/// file://source/x.d makes `source` the URI authority and the client opens the
/// non-existing /x.d.
void writeFileUri(ref OutBuffer buf, const(char)[] filename)
{
    if (isUri(filename))
        return buf.writestring(FileName.sansExt(filename));
    if (!FileName.absolute(filename))
    {
        OutBuffer nameBuf;
        nameBuf.writestring(filename);
        filename = FileName.toAbsolute(nameBuf.peekChars()).toDString();
    }
    buf.writestring("file://");
    version (Windows)
    {
        if (filename.length >= 2 && filename[1] == ':')
            buf.writeByte('/');
    }
    foreach (char c; filename)
    {
        version (Windows)
            if (c == '\\')
                c = '/';
        const unreserved = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
            || c == '-' || c == '.' || c == '_' || c == '~' || c == '/';
        version (Windows)
            const keep = unreserved || c == ':';
        else
            const keep = unreserved;
        if (keep)
            buf.writeByte(c);
        else
            buf.printf("%%%02X", cast(uint) cast(ubyte) c);
    }
}

/// Number of UTF-16 code units needed for the UTF-8 text `s`
size_t utf16Length(const(char)[] s) nothrow @nogc
{
    size_t n = 0;
    foreach (char c; s)
    {
        if ((c & 0xC0) != 0x80)
            n++;
        if (c >= 0xF0)
            n++;
    }
    return n;
}

/// Byte offset in `line` of the character `units` UTF-16 code units in
size_t utf16ToByteOffset(const(char)[] line, size_t units) nothrow @nogc
{
    size_t n = 0;
    foreach (i, char c; line)
    {
        if ((c & 0xC0) != 0x80)
        {
            if (n >= units)
                return i;
            n++;
            if (c >= 0xF0)
                n++;
        }
    }
    return line.length;
}

/// The text of 0-based line `line` in `content`, without its line terminator
const(char)[] lineSlice(const(char)[] content, int line) nothrow @nogc
{
    size_t start = 0;
    for (int l = 0; l < line; l++)
    {
        while (start < content.length && content[start] != '\n')
            start++;
        if (start < content.length)
            start++;
    }
    size_t end = start;
    while (end < content.length && content[end] != '\n' && content[end] != '\r')
        end++;
    return content[start .. end];
}

/// Convert the 1-based byte column `byteColumn` on the line of `sl` to the
/// client's 0-based column
int clientColumn(bool utf16, SourceLoc sl, int byteColumn)
{
    const col = byteColumn > 0 ? byteColumn - 1 : 0;
    const content = sl.fileContent;
    if (!utf16 || content.length == 0)
        return col;
    size_t start = sl.fileOffset < content.length ? sl.fileOffset : content.length;
    while (start > 0 && content[start - 1] != '\n')
        start--;
    size_t end = start;
    while (end < content.length && end - start < col && content[end] != '\n' && content[end] != '\r')
        end++;
    return cast(int) utf16Length(content[start .. end]);
}

/// Convert the client's 0-based column on 0-based `line` of `content` to a
/// 0-based byte column
int byteColumn(bool utf16, const(char)[] content, int line, int character)
{
    if (!utf16)
        return character;
    return cast(int) utf16ToByteOffset(lineSlice(content, line), character);
}

/// The byte offset of the 0-based, byte column `pos` in `content`
size_t byteOffset(const(char)[] content, Position pos)
{
    size_t off = 0;
    for (int line = 0; line < pos.line && off < content.length; off++)
    {
        if (content[off] == '\n')
            line++;
    }
    off += pos.character;
    if (off > content.length)
        off = content.length;
    return off;
}

/// Apply the content changes of a didChange notification to the document
/// text `content`
string applyContentChanges(bool utf16, string content, ContentChange[] changes)
{
    foreach (ref change; changes)
    {
        if (change.range.start.line < 0)
        {
            content = change.text;
            continue;
        }
        Position start = change.range.start;
        Position end = change.range.end;
        start.character = byteColumn(utf16, content, start.line, start.character);
        end.character = byteColumn(utf16, content, end.line, end.character);
        const startOff = byteOffset(content, start);
        size_t endOff = byteOffset(content, end);
        if (endOff < startOff)
            endOff = startOff;
        content = content[0 .. startOff] ~ change.text ~ content[endOff .. $];
    }
    return content;
}

/// Write an LSP Range for `len` bytes at `sl`
void writeRange(ref OutBuffer buf, bool utf16, SourceLoc sl, int len)
{
    const start = clientColumn(utf16, sl, sl.column);
    const end = clientColumn(utf16, sl, sl.column + len);
    buf.printf(`{"start":{"line":%d,"character":%d},"end":{"line":%d,"character":%d}}`,
        sl.line - 1, start, sl.line - 1, end);
}

/// Write an LSP Location JSON object for `len` bytes at `sl`
void writeLocationAt(ref OutBuffer buf, bool utf16, SourceLoc sl, int len)
{
    buf.writestring(`{"uri":"`);
    writeFileUri(buf, sl.filename);
    buf.writestring(`","range":`);
    writeRange(buf, utf16, sl, len);
    buf.writestring(`}`);
}

unittest
{
    import dmd.errorsink : ErrorSinkStderr;
    import dmd.root.json : jsonParse;

    scope eSink = new ErrorSinkStderr();
    JsonRpc result;
    jsonParse(result, `
    {
        "jsonrpc": "2.0",
        "id": 1,
        "array": [],
        "method": "textDocument/definition",
        "params": {
            "textDocument": { "uri": "file:///path/to/file" },
            "position": { "line": 10, "character": 5 }
        }
    }`, eSink);

    assert(result.id == 1);
    assert(result.method == "textDocument/definition");
    assert(result.params.textDocument.uri == "file:///path/to/file");
    assert(result.params.position.line == 10);
    assert(result.params.position.character == 5);

    string initialize = `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":20036,"clientInfo":{"name":"Sublime Text LSP","version":"2.3.0"},"rootUri":"file:///home/dennis/repos/dmd","rootPath":"/home/dennis/repos/dmd","workspaceFolders":[{"name":"dmd","uri":"file:///home/dennis/repos/dmd"}],"capabilities":{"general":{"regularExpressions":{"engine":"ECMAScript"},"markdown":{"parser":"Python-Markdown","version":"3.2.2"},"positionEncodings":["utf-16","utf-8"]},"textDocument":{"synchronization":{"dynamicRegistration":true,"didSave":true,"willSave":true,"willSaveWaitUntil":true},"hover":{"dynamicRegistration":true,"contentFormat":["markdown","plaintext"]},"completion":{"dynamicRegistration":true,"completionItem":{"snippetSupport":true,"deprecatedSupport":true,"documentationFormat":["markdown","plaintext"],"tagSupport":{"valueSet":[1]},"resolveSupport":{"properties":["detail","documentation","additionalTextEdits"]},"insertReplaceSupport":true,"insertTextModeSupport":{"valueSet":[2]},"labelDetailsSupport":true},"completionItemKind":{"valueSet":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25]},"insertTextMode":2,"completionList":{"itemDefaults":["editRange","insertTextFormat","data"]}},"signatureHelp":{"dynamicRegistration":true,"contextSupport":true,"signatureInformation":{"activeParameterSupport":true,"documentationFormat":["markdown","plaintext"],"parameterInformation":{"labelOffsetSupport":true}}},"references":{"dynamicRegistration":true},"documentHighlight":{"dynamicRegistration":true},"documentSymbol":{"dynamicRegistration":true,"hierarchicalDocumentSymbolSupport":true,"symbolKind":{"valueSet":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26]},"tagSupport":{"valueSet":[1]}},"semanticTokens":{"dynamicRegistration":true,"requests":{"range":true,"full":{"delta":true}},"tokenTypes":["namespace","type"],"tokenModifiers":["declaration"],"formats":["relative"],"overlappingTokenSupport":false,"multilineTokenSupport":true,"augmentsSyntaxTokens":true}},"workspace":{"applyEdit":true,"workspaceEdit":{"documentChanges":true,"failureHandling":"abort"},"workspaceFolders":true,"configuration":true},"window":{"showDocument":{"support":true},"workDoneProgress":true}},"initializationOptions":{}}}`;
    jsonParse(result, initialize, eSink);
    assert(result.params.capabilities.general.positionEncodings == ["utf-16", "utf-8"]);

    // textDocument/didOpen: params.textDocument.text contains the full file content
    JsonRpc didOpen;
    jsonParse(didOpen, `{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///foo.d","languageId":"d","version":1,"text":"module foo;\nint x = 5;\n"}}}`, eSink);
    assert(didOpen.id == -1);
    assert(didOpen.method == "textDocument/didOpen");
    assert(didOpen.params.textDocument.uri == "file:///foo.d");
    assert(didOpen.params.textDocument.text == "module foo;\nint x = 5;\n");

    // textDocument/didChange: contentChanges[0].text is the full new content (Full sync)
    JsonRpc didChange;
    jsonParse(didChange, `{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///foo.d","version":2},"contentChanges":[{"text":"module foo;\nint x = 42;\n"}]}}`, eSink);
    assert(didChange.method == "textDocument/didChange");
    assert(didChange.params.textDocument.uri == "file:///foo.d");
    assert(didChange.params.contentChanges.length == 1);
    assert(didChange.params.contentChanges[0].text == "module foo;\nint x = 42;\n");
    assert(didChange.params.contentChanges[0].range.start.line == -1);

    JsonRpc ranged;
    jsonParse(ranged, `{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///foo.d","version":3},"contentChanges":[{"range":{"start":{"line":1,"character":8},"end":{"line":1,"character":9}},"rangeLength":1,"text":"7"},{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}},"text":"// c\n"}]}}`, eSink);
    assert(ranged.params.contentChanges.length == 2);
    assert(ranged.params.contentChanges[0].range.start == Position(1, 8));
    assert(applyContentChanges(true, "module foo;\nint x = 5;\n", ranged.params.contentChanges) == "// c\nmodule foo;\nint x = 7;\n");

    assert(applyContentChanges(true, "auto s = \"\U0001F600\"; int y;\n", [ContentChange(Range(Position(0, 15), Position(0, 16)), "z")])
        == "auto s = \"\U0001F600\"; znt y;\n");
    assert(applyContentChanges(false, "auto s = \"\U0001F600\"; int y;\n", [ContentChange(Range(Position(0, 15), Position(0, 16)), "z")])
        == "auto s = \"\U0001F600\"z int y;\n");

    version (Windows)
    {
        assert(uriFilename("file:///c%3A/a/b.d") == `C:\a\b.d`);
        OutBuffer winUri;
        writeFileUri(winUri, `C:\a b\c.d`);
        assert(winUri.peekChars().toDString() == "file:///C:/a%20b/c.d");
    }
    else
        assert(uriFilename("file:///home/a%20b/c%C3%A9.d") == "/home/a b/cé.d");
    assert(uriFilename("untitled:Untitled-1") == "untitled:Untitled-1.d");
    OutBuffer untitled;
    writeFileUri(untitled, "untitled:Untitled-1.d");
    assert(untitled.peekChars().toDString() == "untitled:Untitled-1");
    OutBuffer uri;
    writeFileUri(uri, "/home/a b/cé.d");
    assert(uri.peekChars().toDString() == "file:///home/a%20b/c%C3%A9.d");
}

unittest
{
    const text = "abc\ndef\n";
    assert(byteOffset(text, Position(1, 2)) == 6);
    assert(lineSlice("ab\ncd\r\nef", 1) == "cd");
    assert(lineSlice("ab\ncd\r\nef", 2) == "ef");
    assert(lineSlice("ab", 3) == "");
    assert(utf16Length("aé😀b") == 5);
    assert(utf16ToByteOffset("aé😀b", 2) == 3);
    assert(utf16ToByteOffset("aé😀b", 4) == 7);
    assert(utf16ToByteOffset("aé😀b", 9) == 8);
}
