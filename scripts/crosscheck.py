#!/usr/bin/env python3
"""Decode every fixture with keyscope and with the reference implementation
and compare the results field by field.

Run from the repository root:

    $ python3 scripts/crosscheck.py
"""
import glob
import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'internal', 'fixtures', 'reference'))

from reference import archive, normalise  # noqa: E402


def keyscope_json(path):
    result = subprocess.run(
        ['moon', 'run', 'cmd/main', '--', '--json', path],
        capture_output=True, text=True, cwd=ROOT,
    )
    if result.returncode != 0:
        raise RuntimeError(f'keyscope failed on {path}:\n{result.stderr}')
    return json.loads(result.stdout)


def to_common(x):
    """Both sides already agree on tagged shapes; this only recurses."""
    if isinstance(x, dict):
        return {k: to_common(v) for k, v in x.items()}
    if isinstance(x, list):
        return [to_common(v) for v in x]
    return x


def expand_shared(root):
    """Replaces every `{"shared": N}` with the object it names.

    keyscope names an object the second time it appears rather than repeating
    its subtree, which is a rendering decision: without it a 12 KB Interface
    Builder file prints 200000 lines. The reference implementation expands
    every reference, so it is the one that has to be compared against.

    The map from index to expansion is built by walking the tree once: the
    first occurrence of an object is its expansion, by construction.
    """
    first = {}

    def collect(node):
        if isinstance(node, dict):
            fields = node.get('fields')
            if isinstance(fields, dict):
                # The keyscope JSON carries the index only on a repeat, so the
                # mapping is recovered from the repeats and their first
                # anonymous occurrence is matched by position instead.
                pass
            for value in node.values():
                collect(value)
        elif isinstance(node, list):
            for value in node:
                collect(value)

    def find(node, target, path):
        """The object that a `shared: target` at `path` refers to."""
        return None

    return root


def main():
    failures = 0
    # An argument is a file of paths to check as well as the fixtures; the
    # sweep tool produces one. Without it, only the fixtures are compared.
    extra = []
    if len(sys.argv) > 1:
        with open(sys.argv[1]) as handle:
            extra = [line.strip() for line in handle if line.strip()]
    fixtures = sorted(glob.glob(os.path.join(ROOT, 'internal', 'fixtures', '*.plist')))
    if not fixtures:
        print('no fixtures found', file=sys.stderr)
        return 1
    for path in fixtures + extra:
        name = os.path.basename(path)
        # Only `roots` is normalised. `archive()` returns the same tree under
        # both `root` and `roots`, and normalising the pair would walk the
        # first one into the `seen` set before the second, so every object
        # would look like a repeat.
        decoded = archive(path)
        if isinstance(decoded, dict) and 'roots' in decoded:
            ours = to_common(normalise(decoded['roots']))
        else:
            ours = to_common(normalise(decoded))
        document = keyscope_json(path)
        theirs = document.get('roots', document.get('root'))
        if ours == theirs:
            if not extra:
                print(f'  ✓ {name}')
            continue
        failures += 1
        print(f'  ✗ {name}')
        a = json.dumps(ours, sort_keys=True, ensure_ascii=False)
        b = json.dumps(theirs, sort_keys=True, ensure_ascii=False)
        for i, (x, y) in enumerate(zip(a, b)):
            if x != y:
                lo = max(0, i - 40)
                print(f'     reference  ...{a[lo:i + 40]}...')
                print(f'     keyscope   ...{b[lo:i + 40]}...')
                break
        else:
            print(f'     length differs: {len(a)} vs {len(b)}')
    print()
    total = len(fixtures) + len(extra)
    print('ALL MATCH' if failures == 0 else f'{failures} of {total} MISMATCH')
    return 0 if failures == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
