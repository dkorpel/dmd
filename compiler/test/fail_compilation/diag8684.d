/*
TEST_OUTPUT:
---
fail_compilation/diag8684.d(10): Error: found `;` when expecting `)`
---
*/

int foo(int n, int m)
{
    int x = foo( 5, m;
    for (int q=0; q<10; ++q){
       ++q;
    }
    return  2;
}
