module archive;

import std.conv : to;
import std.string : stripRight;

// Count the object modules in an `ar` archive, leaving out its symbol index and long names table
long countMembers(const(ubyte)[] data)
{
    enum magic = "!<arch>\n";
    if (data.length < magic.length || data[0 .. magic.length] != magic)
        throw new Exception("not an ar archive");

    long members;
    for (size_t pos = magic.length; pos + 60 <= data.length; )
    {
        const name = (cast(const(char)[]) data[pos .. pos + 16]).stripRight;
        const size = (cast(const(char)[]) data[pos + 48 .. pos + 58]).stripRight.to!size_t;
        if (name != "/" && name != "//")
            members++;
        pos += 60 + size + (size & 1);
    }
    return members;
}

unittest
{
    import std.format : format;

    static ubyte[] member(string name, string content)
    {
        auto padding = content.length & 1 ? "\n" : "";
        return cast(ubyte[]) format("%-16s%-12s%-6s%-6s%-8s%-10s`\n%s%s",
            name, 0, 0, 0, 644, content.length, content, padding);
    }

    // odd sizes get a padding byte
    auto ar = cast(ubyte[]) "!<arch>\n".dup;
    ar ~= member("/", "\0\0\0\0") ~ member("//", "long_name.o/\n");
    ar ~= member("a.o/", "abc") ~ member("b.o/", "abcd");
    assert(countMembers(ar) == 2);
}
