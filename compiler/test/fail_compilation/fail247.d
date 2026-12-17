/*
TEST_OUTPUT:
---
fail_compilation/fail247.d-mixin-9(9): Error: identifier expected, not `End of File`
fail_compilation/fail247.d-mixin-9(9): Error: found `End of File` when expecting `;` following template mixin
---
*/

mixin(`mixin`);
