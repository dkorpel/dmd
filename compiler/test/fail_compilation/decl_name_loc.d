/*
TEST_OUTPUT:
---
fail_compilation/decl_name_loc.d(12): Error: enum `decl_name_loc.E` conflicts with enum `decl_name_loc.E` at fail_compilation/decl_name_loc.d(10)
fail_compilation/decl_name_loc.d(17): Error: alias `decl_name_loc.var` conflicts with variable `decl_name_loc.var` at fail_compilation/decl_name_loc.d(15)
---
*/

enum
    E { a }
enum
    E { b }

int
    var;
alias int
    var;
