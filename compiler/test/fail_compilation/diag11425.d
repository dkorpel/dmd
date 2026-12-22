/*
TEST_OUTPUT:
---
fail_compilation/diag11425.d(16): Error: variable `x` is shadowing variable `diag11425.main.x`
fail_compilation/diag11425.d(13):        declared here
fail_compilation/diag11425.d(20): Error: variable `x` is shadowing variable `diag11425.main.x`
fail_compilation/diag11425.d(13):        declared here
---
*/

void main()
{
    int x;

    {
        int x = 1;
    }

    if (
        auto x = 2) {}
}
