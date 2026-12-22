/**
 * Spell checker
 *
 * Does not have any dependencies on the rest of DMD.
 *
 * Copyright: Copyright (C) 1999-2026 by The D Language Foundation, All Rights Reserved
 * Authors:   Walter Bright, https://www.digitalmars.com
 * License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0)
 * Source:    $(LINK2 https://github.com/dlang/dmd/blob/master/compiler/src/dmd/root/speller.d, root/_speller.d)
 * Documentation:  https://dlang.org/phobos/dmd_root_speller.html
 * Coverage:    https://codecov.io/gh/dlang/dmd/src/master/compiler/src/dmd/root/speller.d
 */

module dmd.root.speller;

/**************************************************
 * Looks for correct spelling.
 * Looks a distance of up to two: one insertion, deletion, substitution
 * or transposition, or replacing up to two adjacent characters by up to two others.
 * Params:
 *      seed = wrongly spelled word
 *      dg = search delegate of the form `T delegate(const(char)[] p, out int cost)`
 *      dictionary = function of the form `int dictionary(scope int delegate(const(char)[]) nothrow)`
 *              calling its argument with each candidate word
 * Returns:
 *      T.init = no correct spellings found,
 *      otherwise the value returned by dg() for the closest correct spelling with the lowest cost
 */
auto speller(alias dg, alias dictionary)(const(char)[] seed)
if (isSearchFunction!dg)
{
    const maxdist = seed.length < 4 ? seed.length / 2 : 2;
    const(char)[][][2] candidates;
    dictionary((const(char)[] word) nothrow {
        const dist = distance(seed, word);
        if (dist >= 1 && dist <= maxdist)
            candidates[dist - 1] ~= word;
        return 0;
    });

    searchFunctionType!dg best;
    foreach (words; candidates[0 .. maxdist])
    {
        int bestCost = int.max;
        const(char)[] bestWord;
        foreach (word; words)
        {
            int cost;
            auto p = dg(word, cost);
            // compare the word too, so the result doesn't depend on the dictionary's order
            if (p && (cost < bestCost || cost == bestCost && word < bestWord))
            {
                best = p;
                bestCost = cost;
                bestWord = word;
            }
        }
        if (best)
            break;
    }
    return best;
}

private:

enum isSearchFunction(alias fun) = is(searchFunctionType!fun);
alias searchFunctionType(alias fun) = typeof(() {int x; return fun("", x);}());

/*************************************
 * Returns: the distance between `a` and `b` as `speller` defines it:
 *      0 if they're equal, 3 if it's more than 2
 */
int distance(const(char)[] a, const(char)[] b) @safe pure nothrow @nogc
{
    if (a.length > b.length + 2 || b.length > a.length + 2)
        return 3;
    size_t prefix = 0;
    while (prefix < a.length && prefix < b.length && a[prefix] == b[prefix])
        prefix++;
    size_t suffix = 0;
    while (prefix + suffix < a.length && prefix + suffix < b.length &&
           a[$ - 1 - suffix] == b[$ - 1 - suffix])
        suffix++;
    // `a[prefix .. $ - suffix]` is replaced by `b[prefix .. $ - suffix]`
    const na = a.length - prefix - suffix;
    const nb = b.length - prefix - suffix;
    if (na == 0 && nb == 0)
        return 0;
    if (na <= 1 && nb <= 1)
        return 1;
    if (na == 2 && nb == 2 && a[prefix] == b[prefix + 1] && a[prefix + 1] == b[prefix])
        return 1; // transposition
    return na <= 2 && nb <= 2 ? 2 : 3;
}

/************************************* Tests ***********************/

unittest
{
    static immutable string[][] cases =
    [
        ["hello", "hell", "y"],
        ["hello", "hel", "y"],
        ["hello", "ello", "y"],
        ["hello", "llo", "y"],
        ["hello", "hellox", "y"],
        ["hello", "helloxy", "y"],
        ["hello", "xhello", "y"],
        ["hello", "xyhello", "y"],
        ["hello", "ehllo", "y"],
        ["hello", "helol", "y"],
        ["hello", "abcd", "n"],
        ["hello", "helxxlo", "y"],
        ["hello", "ehlxxlo", "n"],
        ["hello", "heaao", "y"],
        ["_123456789_123456789_123456789_123456789", "_123456789_123456789_123456789_12345678", "y"],
    ];
    string word;

    string speller_test(const(char)[] s, ref int cost)
    {
        cost = 0;
        return s == word ? word : null;
    }

    int dictionary(scope int delegate(const(char)[]) nothrow dg)
    {
        return dg(word);
    }

    foreach (testCase; cases)
    {
        word = testCase[1];
        auto p = speller!(speller_test, dictionary)(testCase[0]);
        assert((p !is null) == (testCase[2][0] == 'y'), testCase[1]);
    }

    // The lowest cost wins, then the first word in sorted order
    static immutable string[] words = ["hellp", "hellq", "hallo", "helo"];
    int cost(const(char)[] s) { return s == "hellq" ? 1 : 2; }
    string search(const(char)[] s, ref int c)
    {
        c = cost(s);
        return s.idup;
    }
    int all(scope int delegate(const(char)[]) nothrow dg)
    {
        foreach (w; words)
            if (auto r = dg(w))
                return r;
        return 0;
    }
    assert(speller!(search, all)("hello") == "hellq");
    assert(speller!(search, all)("hellx") == "hellq");
    assert(speller!(search, all)("hallp") == "hallo");
}
