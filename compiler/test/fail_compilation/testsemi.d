/* TEST_OUTPUT:
---
fail_compilation/testsemi.d(101): Error: found `static` when expecting `;` following module declaration
fail_compilation/testsemi.d(102): Error: found `int` when expecting `;` following static assert
fail_compilation/testsemi.d(109): Error: found `alias` when expecting `;` following alias reassignment
fail_compilation/testsemi.d(112): Error: found `}` when expecting `;` following invariant
fail_compilation/testsemi.d(117): Error: found `int` when expecting `;` following `alias Identifier this`
fail_compilation/testsemi.d(123): Error: found `int` when expecting `;` following mixin
fail_compilation/testsemi.d(129): Error: found `int` when expecting `;` following `import` Expression
fail_compilation/testsemi.d(135): Error: expression expected, not `if`
fail_compilation/testsemi.d(135): Error: semicolon needed to end declaration of `b`, instead of `if`
fail_compilation/testsemi.d(134):        `b` declared here
fail_compilation/testsemi.d(137): Error: expression expected, not `foreach`
fail_compilation/testsemi.d(137): Error: found `foreach` when expecting `;` following `return` statement
fail_compilation/testsemi.d(141): Error: `;` expected
fail_compilation/testsemi.d(144): Error: found `int` when expecting `;` following template mixin
---
 */

module testsemi

#line 100

static assert(1)
int x;

template map(alias F, Args...)
{
    alias A = AliasSeq!();
    static foreach (Arg; Args)
        A = AliasSeq!(A, F!Arg)
    alias staticMap = A;
}

class C { invariant(3) }

class D
{
    alias x this
    int x;
}

void test1()
{
    mixin("int x;")
    int y;
}

void test2()
{
    import(1)
    int z;
}

void test3(int a)
{
    int b =
    if (a) { b = 1; }
    return
    foreach (i; 0 .. a) {}
}

import nonexistent : sym
int test4;

mixin Foo!int
int test5;
