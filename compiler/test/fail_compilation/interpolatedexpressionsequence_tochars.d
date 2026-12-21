/* TEST_OUTPUT:
---
fail_compilation/interpolatedexpressionsequence_tochars.d(9): Error: found `b` when expecting `;` following expression
fail_compilation/interpolatedexpressionsequence_tochars.d(9):        expression: `a = i"x"`
---
*/
void f()
{
    a = i"x" b c;
}
