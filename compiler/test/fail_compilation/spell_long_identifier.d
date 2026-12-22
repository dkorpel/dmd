/*
TEST_OUTPUT:
---
fail_compilation/spell_long_identifier.d(20): Error: undefined identifier `$r:a{2000}bc$`, did you mean variable `$r:a{2002}$`?
---
*/

// The spell checker used to take minutes on long identifiers

string repeat(string s, size_t n)
{
    string r;
    foreach (i; 0 .. n)
        r ~= s;
    return r;
}

enum name = repeat("a", 2000);
mixin("int " ~ name ~ "aa;");
void f() { mixin(name ~ "bc = 1;"); }
