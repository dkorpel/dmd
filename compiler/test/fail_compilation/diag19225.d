/*
TEST_OUTPUT:
---
fail_compilation/diag19225.d(13): Error: basic type expected, not `else`
fail_compilation/diag19225.d(13):        There's no `static else`, use `else` instead.
fail_compilation/diag19225.d(13): Error: found `else` without a corresponding `if`, `version` or `debug` statement
---
*/

void main()
{
    static if (true) {}
    static else {}
}
