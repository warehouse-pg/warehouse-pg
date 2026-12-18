#!/usr/bin/env python3
"""check_copied_funcs.py

pg_hint_plan plans every query that carries a hint with its own copy of the
join search: gpcontrib/pg_hint_plan/core.c and make_join_rel.c hold functions
copied from src/backend/optimizer/path/allpaths.c and joinrels.c, most of them
static there.  A copy that falls behind the planner makes a hinted query plan
differently from the same query without a hint, up to wrong results.

This guard fails when a copied function differs from the planner's.  The one
allowed difference is the block that pg_hint_plan adds to make_join_rel(),
between its START and END marker comments.

Usage (run from the repo root):
    gpcontrib/pg_hint_plan/check_copied_funcs.py          # check
    gpcontrib/pg_hint_plan/check_copied_funcs.py --fix    # rewrite the copies from the planner

A function that the planner gains and the copies call has to be added to
core.c by hand (static in the planner) or exported from the planner; after
that this guard keeps it current.

A copied function that is no longer in the planner files (renamed, removed or
moved) fails the check too: there is nothing left to compare it with.
"""
import difflib
import re
import sys

PLANNER = ('src/backend/optimizer/path/allpaths.c',
           'src/backend/optimizer/path/joinrels.c')
COPIES = ('gpcontrib/pg_hint_plan/core.c',
          'gpcontrib/pg_hint_plan/make_join_rel.c')
START = 'START: HERE IS THE PART WHICH ADDED FOR PG_HINT_PLAN'
END = 'END: HERE IS THE PART WHICH ADDED FOR PG_HINT_PLAN'
# functions in the copy files that are pg_hint_plan's own, not copies
OWN = ('adjust_rows',)
# the planner line that the pg_hint_plan block of make_join_rel() goes before
ANCHOR = "If we've already proven this join is empty"


def functions(path):
    """Return the file's lines and {name: (first, last)} for every function
    definition: from the line holding the name to the closing brace."""
    with open(path) as f:
        lines = f.read().split('\n')
    found = {}
    i = 0
    while i < len(lines):
        m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)\(', lines[i])
        if m:
            j = i
            while j < len(lines) and lines[j] != '{' and not lines[j].endswith(';'):
                j += 1
            if j < len(lines) and lines[j] == '{':
                k = j
                while lines[k] != '}':
                    k += 1
                found[m.group(1)] = (i, k)
                i = k
        i += 1
    return lines, found


def hint_block(body):
    """Return (first, last) of the pg_hint_plan block in make_join_rel(),
    including the blank line that follows it."""
    first = next(i for i, l in enumerate(body) if START in l)
    last = next(i for i, l in enumerate(body) if END in l)
    if last + 1 < len(body) and body[last + 1] == '':
        last += 1
    return first, last


def main():
    fix = '--fix' in sys.argv[1:]
    planner = {}
    for path in PLANNER:
        lines, found = functions(path)
        for name, (a, b) in found.items():
            planner[name] = lines[a:b + 1]

    stale = 0
    missing = 0
    for path in COPIES:
        lines, found = functions(path)
        out = []
        pos = 0
        for name, (a, b) in sorted(found.items(), key=lambda x: x[1]):
            copy = lines[a:b + 1]
            want = planner.get(name)
            out += lines[pos:a]
            pos = b + 1
            if name in OWN:
                out += copy
                continue
            if want is None:
                # renamed, removed or moved in the planner: nothing to compare
                # with, so do not let it pass unseen
                stale += 1
                missing += 1
                print('NO ORIGINAL: %s() in %s is not in %s' %
                      (name, path, ' or '.join(PLANNER)))
                out += copy
                continue
            if name == 'make_join_rel':
                first, last = hint_block(copy)
                block = copy[first:last + 1]
                at = next(i for i, l in enumerate(want) if ANCHOR in l) - 1
                want = want[:at] + block + want[at:]
            if copy != want:
                stale += 1
                print('STALE COPY: %s() in %s differs from the planner' % (name, path))
                for l in difflib.unified_diff(copy, want, 'copy', 'planner',
                                              lineterm='', n=2):
                    print('    ' + l)
            out += want
        out += lines[pos:]
        if fix:
            with open(path, 'w') as f:
                f.write('\n'.join(out))

    if missing:
        print()
        print('pg_hint_plan copies FAILED: %d copied function(s) have no original;' % missing)
        print('update the copy by hand, or list it in OWN if it is not a copy.')
        return 1
    if stale and fix:
        print('rewrote %d function(s); rebuild and run planhints, rowhints '
              'and joinhints' % stale)
        return 0
    if stale:
        print()
        print('pg_hint_plan copies FAILED: %d function(s) differ from the planner.' % stale)
        print('Run gpcontrib/pg_hint_plan/check_copied_funcs.py --fix, rebuild, and run')
        print('the planhints, rowhints and joinhints tests.')
        return 1
    print('pg_hint_plan copies OK: every copied planner function is current')
    return 0


if __name__ == '__main__':
    sys.exit(main())
