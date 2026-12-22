/*
TEST_OUTPUT:
---
fail_compilation/foreach_var_loc.d(35): Error: declaration `foreach_var_loc.main.a` is already defined
fail_compilation/foreach_var_loc.d(35):        `variable` `a` is defined here
fail_compilation/foreach_var_loc.d(37): Error: declaration `foreach_var_loc.main.b` is already defined
fail_compilation/foreach_var_loc.d(37):        `variable` `b` is defined here
fail_compilation/foreach_var_loc.d(39): Error: declaration `foreach_var_loc.main.d` is already defined
fail_compilation/foreach_var_loc.d(39):        `alias` `d` is defined here
fail_compilation/foreach_var_loc.d(41): Error: declaration `foreach_var_loc.main.f` is already defined
fail_compilation/foreach_var_loc.d(41):        `variable` `f` is defined here
fail_compilation/foreach_var_loc.d(43): Error: declaration `foreach_var_loc.main.g` is already defined
fail_compilation/foreach_var_loc.d(43):        `alias` `g` is defined here
fail_compilation/foreach_var_loc.d(45): Error: declaration `foreach_var_loc.main.h` is already defined
fail_compilation/foreach_var_loc.d(45):        `variable` `h` is defined here
fail_compilation/foreach_var_loc.d(47): Error: declaration `foreach_var_loc.main.i` is already defined
fail_compilation/foreach_var_loc.d(47):        `variable` `i` is defined here
fail_compilation/foreach_var_loc.d(49): Error: declaration `foreach_var_loc.main.__foreachbody_L48_C5.k` is already defined
fail_compilation/foreach_var_loc.d(49):        `variable` `k` is defined here
fail_compilation/foreach_var_loc.d(51): Error: declaration `foreach_var_loc.main.m` is already defined
fail_compilation/foreach_var_loc.d(51):        `variable` `m` is defined here
fail_compilation/foreach_var_loc.d(51): Error: declaration `foreach_var_loc.main.m` is already defined
fail_compilation/foreach_var_loc.d(51):        `variable` `m` is defined here
---
*/

alias Seq(T...) = T;
struct Pair { Seq!(int, int) t; alias t this; }
struct Range { int front; bool empty; void popFront() {} }
struct PairRange { Pair front; bool empty; void popFront() {} }

void main()
{
    foreach (
        a; [1]) { int a; }
    foreach (
        b, c; [1]) { int b; }
    foreach (
        ref d, e; [1]) { int d; }
    foreach (
        f; 0 .. 3) { int f; }
    foreach (
        ref g; 0 .. 3) { int g; }
    foreach (
        h; Range()) { int h; }
    foreach (
        i, j; PairRange()) { int i; }
    foreach (
        k, l; [1: 2]) { int k; }
    foreach (
        m, n; Seq!(1, 2)) { int m; }
}
