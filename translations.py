#!/usr/bin/env python3
"""Finds all text in the Swift source.  translations.py list: text without L(…)  |  translations.py check: missing or unused translations"""
import glob, json, re, sys, os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
def literals(t):
    """(start, end, key) of every string, including those nested in an inserted value; skips comments and raw strings."""
    out = []
    def read(i):                       # i is at the opening quote
        b = i; triple = t.startswith('"""', i); i += 3 if triple else 1; s = ''; n = 0
        while True:
            if t.startswith('"""' if triple else '"', i):
                e = i + (3 if triple else 1)
                if not triple: out.append((b, e, s))
                return e
            if t[i] == '\\' and t[i+1] == '(':
                i += 2; d = 1
                while d:
                    if t[i] == '"': i = read(i); continue
                    d += (t[i] == '(') - (t[i] == ')'); i += 1
                s += '{%d}' % n; n += 1
            elif t[i] == '\\':
                m = re.match(r'\\u\{([0-9a-fA-F]+)\}', t[i:])
                if m: s += chr(int(m[1], 16)); i += m.end()
                else: s += {'n': '\n', 't': '\t', '0': '\0', 'r': '\r'}.get(t[i+1], t[i+1]); i += 2
            else: s += t[i]; i += 1
    i = 0
    while i < len(t):
        if t.startswith('//', i): i = t.find('\n', i); i = len(t) if i < 0 else i
        elif t.startswith('/*', i): i = t.index('*/', i) + 2
        elif t.startswith('#"', i): i = t.index('"#', i + 2) + 2
        elif t[i] == '"': i = read(i)
        else: i += 1
    return out
def esc(s): return s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n')
if __name__ == '__main__':
    source = {p: open(p).read() for p in sorted(glob.glob('Sources/*.swift'))}
    every = [(p, t, l) for p, t in source.items() for l in literals(t)]
    if sys.argv[1] == 'list':
        for p, t, (b, e, s) in every:
            if t[max(b-2, 0):b] != 'L(' and re.search(r'[A-Za-zé]{2}', s): print(p, t.count('\n', 0, b) + 1, json.dumps(s, ensure_ascii=False), sep='\t')
    else:
        used = {s for p, t, (b, e, s) in every if t[max(b-2, 0):b] == 'L('}
        bad = 0
        for lang in ['nl']:
            v = {}
            for r in open(f'{lang}.lproj/Localizable.strings'):
                m = re.match(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', r.rstrip('\n'))
                if m: v[json.loads(f'"{m[1]}"')] = json.loads(f'"{m[2]}"')
            for s in sorted(used - v.keys()): print('MISSING', lang, json.dumps(s, ensure_ascii=False)); bad = 1
            for s in sorted(v.keys() - used): print('UNUSED', lang, json.dumps(s, ensure_ascii=False)); bad = 1
            for s, w in v.items():
                if sorted(re.findall(r'\{\d+\}', s)) != sorted(re.findall(r'\{\d+\}', w)): print('VALUES', s); bad = 1
        print(f'{len(used)} texts translated' if not bad else 'translations incomplete'); sys.exit(bad)
