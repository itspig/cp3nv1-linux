#!/usr/bin/env python3
"""Rewrite angle includes to quoted when the header sits in the same directory.

The Unisoc vendor trees in this donor use e.g. `#include <sprd_mpm.h>` while the header
lives next to the .c; clang then fails with 'file not found with <angled> include;
use "quotes" instead'. Quoted includes search the current directory first, so this
rewrite is semantically identical and matches what clang itself suggests.
"""
import re, sys
from pathlib import Path
INC = re.compile(r'^(\s*#\s*include\s*)<([^>]+)>')

def fix(root):
    n = 0
    for p in Path(root).rglob('*'):
        if p.suffix not in ('.c', '.h'):
            continue
        try:
            data = p.read_text()
        except Exception:
            continue
        lines = data.splitlines(keepends=True)
        changed = False
        out = []
        for ln in lines:
            m = INC.match(ln)
            if m and '/' not in m.group(2) and (p.parent / m.group(2)).is_file():
                body = m.group(1) + '"' + m.group(2) + '"'
                tail = '\r\n' if ln.endswith('\r\n') else ('\n' if ln.endswith('\n') else '')
                out.append(body + tail)
                changed = True
                n += 1
            else:
                out.append(ln)
        if changed:
            p.write_text(''.join(out))
    print('fix-angle-includes: rewrote %d includes under %s' % (n, root))

if __name__ == '__main__':
    fix(sys.argv[1])
