/*
TEST_OUTPUT:
---
fail_compilation/node_loc.d(18): Error: `__traits(getMember, S, "func")` does not give a valid type
fail_compilation/node_loc.d(25): Error: variable `p` is shadowing variable `node_loc.pointerParam.p`
fail_compilation/node_loc.d(23):        declared here
fail_compilation/node_loc.d(32): Error: template instance `node_loc.S.foo!int` does not match template declaration `foo(T)()`
  with `T = int`
  must satisfy the following constraint:
`       is(T == float)`
---
*/

struct S { void foo(T)() if (is(T == float)) {} void func() {} }

void traitsType()
{
    __traits(getMember, S, "func")
        t;
}

void pointerParam(int*
    p)
{
    int p;
}

void dotTemplateInstance()
{
    S s;
    s.
        foo!int();
}
