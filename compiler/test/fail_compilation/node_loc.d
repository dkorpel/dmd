/*
TEST_OUTPUT:
---
fail_compilation/node_loc.d(35): Error: variable `p` is shadowing variable `node_loc.fun.p`
fail_compilation/node_loc.d(33):        declared here
fail_compilation/node_loc.d(42): Error: template instance `node_loc.S.foo!int` does not match template declaration `foo(T)()`
  with `T = int`
  must satisfy the following constraint:
`       is(T == float)`
fail_compilation/node_loc.d(45): Error: template instance `node_loc.bar!int` does not match template declaration `bar(T)(int)`
  with `T = int`
  must satisfy the following constraint:
`       is(T == float)`
fail_compilation/node_loc.d(46): Error: `S(1)` has no effect
fail_compilation/node_loc.d(48): Error: `C(1)` has no effect
fail_compilation/node_loc.d(29): Error: variable `V` is used as a type
fail_compilation/node_loc.d(27):        variable `V` is declared here
fail_compilation/node_loc.d(54): Error: template instance `node_loc.Tmp!1` error instantiating
---
*/

struct S { int x; void foo(T)() if (is(T == float)) {} }
struct C { int x; this(ref C) {} }
void bar(T)(int) if (is(T == float)) {}

template Tmp(
    int V)
{
    V x;
}

void fun(int*
    p)
{
    int p;
}

void test()
{
    S s;
    s.
        foo!int();
    int i;
    i.
        bar!int();
    S
        (1);
    C
        (1);
}

void test2()
{
    alias tmp = Tmp!1;
}
