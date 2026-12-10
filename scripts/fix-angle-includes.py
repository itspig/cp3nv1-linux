#!/usr/bin/env python3
"""Rewrite angle includes to quoted ONLY in the Unisoc vendor driver dirs where the
header sits next to the .c (e.g. drivers/unisoc_platform/**/<x>.c does
`#include <sprd_mpm.h>`). clang rejects that ('file not found with <angled> include;
use "quotes" instead'); quoted includes search the current dir first, so the rewrite
is semantically identical.

Deliberately restricted to drivers/ (never tools/, scripts/, usr/ — rewriting libc
`#include <string.h>` there to a quoted self-include breaks host-tool builds).
"""
import re, sys
from pathlib import Path
INC = re.compile(r'^(\s*#\s*include\s*)<([^>]+)>')

def fix(root):
    root = Path(root)
    n = 0
    for p in (root / 'drivers').rglob('*'):
        if p.suffix not in ('.c', '.h'):
            continue
        try:
            lines = p.read_text().splitlines(keepends=True)
        except Exception:
            continue
        out, changed = [], False
        for ln in lines:
            m = INC.match(ln)
            tgt = m.group(2) if m else None
            if m and '/' not in tgt and tgt != p.name and (p.parent / tgt).is_file():
                tail = '\r\n' if ln.endswith('\r\n') else ('\n' if ln.endswith('\n') else '')
                out.append(m.group(1) + '"' + tgt + '"' + tail)
                changed = True
                n += 1
            else:
                out.append(ln)
        if changed:
            p.write_text(''.join(out))
    print('fix-angle-includes: rewrote %d includes under %s/drivers' % (n, root))

if __name__ == '__main__':
    fix(sys.argv[1])
