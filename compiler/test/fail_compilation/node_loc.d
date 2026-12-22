/*
TEST_OUTPUT:
---
fail_compilation/node_loc.d(73): Error: `__traits(getMember, S, "func")` does not give a valid type
fail_compilation/node_loc.d(80): Error: variable `p` is shadowing variable `node_loc.pointerParam.p`
fail_compilation/node_loc.d(78):        declared here
fail_compilation/node_loc.d(87): Error: template instance `node_loc.S.foo!int` does not match template declaration `foo(T)()`
  with `T = int`
  must satisfy the following constraint:
`       is(T == float)`
fail_compilation/node_loc.d(103): Error: template instance `node_loc.bar!int` does not match template declaration `bar(T)(int)`
  with `T = int`
  must satisfy the following constraint:
`       is(T == float)`
fail_compilation/node_loc.d(104): Error: `S()` has no effect
fail_compilation/node_loc.d(106): Error: `C()` has no effect
fail_compilation/node_loc.d(96): Error: variable `V` is used as a type
fail_compilation/node_loc.d(94):        variable `V` is declared here
fail_compilation/node_loc.d(108): Error: template instance `node_loc.Tmp!1` error instantiating
fail_compilation/node_loc.d(114): Error: variable `x` is shadowing variable `node_loc.ifCondition.x`
fail_compilation/node_loc.d(114):        declared here
fail_compilation/node_loc.d(126): Error: declaration `node_loc.foreachVariables.a` is already defined
fail_compilation/node_loc.d(126):        `variable` `a` is defined here
fail_compilation/node_loc.d(128): Error: declaration `node_loc.foreachVariables.a2` is already defined
fail_compilation/node_loc.d(128):        `variable` `a2` is defined here
fail_compilation/node_loc.d(130): Error: declaration `node_loc.foreachVariables.b` is already defined
fail_compilation/node_loc.d(130):        `variable` `b` is defined here
fail_compilation/node_loc.d(132): Error: declaration `node_loc.foreachVariables.b2` is already defined
fail_compilation/node_loc.d(132):        `variable` `b2` is defined here
fail_compilation/node_loc.d(134): Error: declaration `node_loc.foreachVariables.d` is already defined
fail_compilation/node_loc.d(134):        `alias` `d` is defined here
fail_compilation/node_loc.d(136): Error: declaration `node_loc.foreachVariables.d2` is already defined
fail_compilation/node_loc.d(136):        `alias` `d2` is defined here
fail_compilation/node_loc.d(138): Error: declaration `node_loc.foreachVariables.f` is already defined
fail_compilation/node_loc.d(138):        `variable` `f` is defined here
fail_compilation/node_loc.d(140): Error: declaration `node_loc.foreachVariables.f2` is already defined
fail_compilation/node_loc.d(140):        `variable` `f2` is defined here
fail_compilation/node_loc.d(142): Error: declaration `node_loc.foreachVariables.g` is already defined
fail_compilation/node_loc.d(142):        `alias` `g` is defined here
fail_compilation/node_loc.d(144): Error: declaration `node_loc.foreachVariables.h` is already defined
fail_compilation/node_loc.d(144):        `variable` `h` is defined here
fail_compilation/node_loc.d(146): Error: declaration `node_loc.foreachVariables.h2` is already defined
fail_compilation/node_loc.d(146):        `variable` `h2` is defined here
fail_compilation/node_loc.d(148): Error: declaration `node_loc.foreachVariables.i` is already defined
fail_compilation/node_loc.d(148):        `variable` `i` is defined here
fail_compilation/node_loc.d(150): Error: declaration `node_loc.foreachVariables.i2` is already defined
fail_compilation/node_loc.d(150):        `variable` `i2` is defined here
fail_compilation/node_loc.d(152): Error: declaration `node_loc.foreachVariables.__foreachbody_L151_C5.k` is already defined
fail_compilation/node_loc.d(152):        `variable` `k` is defined here
fail_compilation/node_loc.d(154): Error: declaration `node_loc.foreachVariables.__foreachbody_L153_C5.k2` is already defined
fail_compilation/node_loc.d(154):        `variable` `k2` is defined here
fail_compilation/node_loc.d(156): Error: declaration `node_loc.foreachVariables.m` is already defined
fail_compilation/node_loc.d(156):        `variable` `m` is defined here
fail_compilation/node_loc.d(156): Error: declaration `node_loc.foreachVariables.m` is already defined
fail_compilation/node_loc.d(156):        `variable` `m` is defined here
fail_compilation/node_loc.d(158): Error: declaration `node_loc.foreachVariables.m2` is already defined
fail_compilation/node_loc.d(158):        `variable` `m2` is defined here
fail_compilation/node_loc.d(158): Error: declaration `node_loc.foreachVariables.m2` is already defined
fail_compilation/node_loc.d(158):        `variable` `m2` is defined here
fail_compilation/node_loc.d(160): Error: variable `o` is shadowing variable `node_loc.foreachVariables.__foreachbody_L159_C5.o`
fail_compilation/node_loc.d(160):        declared here
fail_compilation/node_loc.d(162): Error: variable `o2` is shadowing variable `node_loc.foreachVariables.__foreachbody_L161_C5.o2`
fail_compilation/node_loc.d(162):        declared here
fail_compilation/node_loc.d(164): Error: declaration `node_loc.foreachVariables.__foreachbody_L163_C5.q` is already defined
fail_compilation/node_loc.d(164):        `variable` `q` is defined here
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

struct C { this(ref C) {} }
void bar(T)(int) if (is(T == float)) {}

template Tmp(
    int V)
{
    V x;
}

void expressions()
{
    int i;
    i.
        bar!int();
    S
        ();
    C
        ();
    alias tmp = Tmp!1;
}

void ifCondition()
{
    if (
        auto x = 2) { int x; }
}

alias Seq(T...) = T;
struct Pair { Seq!(int, int) t; alias t this; }
struct Range { int front; bool empty; void popFront() {} }
struct PairRange { Pair front; bool empty; void popFront() {} }
struct OpApply { int opApply(int delegate(int) dg) { return 0; } }

void foreachVariables()
{
    foreach (
        a; [1]) { int a; }
    foreach (
        int a2; [1]) { int a2; }
    foreach (
        b, c; [1]) { int b; }
    foreach (
        size_t b2, c2; [1]) { int b2; }
    foreach (
        ref d, e; [1]) { int d; }
    foreach (
        ref size_t d2, e2; [1]) { int d2; }
    foreach (
        f; 0 .. 3) { int f; }
    foreach (
        int f2; 0 .. 3) { int f2; }
    foreach (
        ref g; 0 .. 3) { int g; }
    foreach (
        h; Range()) { int h; }
    foreach (
        int h2; Range()) { int h2; }
    foreach (
        i, j; PairRange()) { int i; }
    foreach (
        int i2, int j2; PairRange()) { int i2; }
    foreach (
        k, l; [1: 2]) { int k; }
    foreach (
        int k2, l2; [1: 2]) { int k2; }
    foreach (
        m, n; Seq!(1, 2)) { int m; }
    foreach (
        size_t m2, n2; Seq!(1, 2)) { int m2; }
    foreach (
        o; OpApply()) { int o; }
    foreach (
        int o2; OpApply()) { int o2; }
    foreach (
        dchar q; "a") { int q; }
}
