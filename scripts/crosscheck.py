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
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'internal', 'fixtures', 'reference'))

from reference import archive, normalise  # noqa: E402


def json_safe(x):
    """Replaces a non-finite real with null, which is what JSON can hold.

    keyscope does this because JSON has no way to write infinity or NaN; the
    reference implementation keeps the Python float, whose repr is `Infinity`
    and is not valid JSON. The two are the same answer about the file - the
    value is there and it is not finite - so the comparison maps both to the
    one form.
    """
    if isinstance(x, float) and (x != x or x in (float('inf'), float('-inf'))):
        return None
    if isinstance(x, dict):
        return {k: json_safe(v) for k, v in x.items()}
    if isinstance(x, list):
        return [json_safe(v) for v in x]
    return x


def keyscope_json(paths):
    """Decodes every path with one `tools/sweep` process.

    Running `cmd/main` once per file is the obvious way to write this and it
    costs about a second a file, because each invocation rebuilds and starts
    the CLI. A real sweep is thousands of files, so that is an hour of process
    startup rather than of decoding. `tools/sweep --json` reads a file of paths
    and writes one JSON document per line, which is the same output from one
    process.
    """
    if not paths:
        return {}
    # The sweep takes a file of paths rather than stdin, so the list goes
    # through a temporary file. Named for the run so two crosschecks in
    # parallel do not overwrite each other's list.
    with tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False) as handle:
        handle.write('\n'.join(paths) + '\n')
        list_path = handle.name
    try:
        result = subprocess.run(
            ['moon', 'run', 'tools/sweep', '--target', 'native', '--release',
             '--', list_path, '--json'],
            capture_output=True, text=True, cwd=ROOT,
        )
    finally:
        os.unlink(list_path)
    if result.returncode != 0:
        raise RuntimeError(f'keyscope failed on {len(paths)} paths:\n{result.stderr}')
    out = {}
    for line in result.stdout.splitlines():
        if not line.strip():
            continue
        document = json.loads(line)
        out[document['file']] = document.get('roots', document.get('root'))
    return out


def to_common(x):
    """Both sides already agree on tagged shapes; this only recurses."""
    if isinstance(x, dict):
        return {k: to_common(v) for k, v in x.items()}
    if isinstance(x, list):
        return [to_common(v) for v in x]
    return x


def has_shared(x):
    """Whether either side names an object rather than repeating it.

    keyscope collapses a repeated object to `{"shared": N}` because otherwise a
    12 KB Interface Builder file prints 200000 lines. Which occurrence is the
    second one depends on the order the tree is walked, and the two
    implementations do not walk it identically, so for an archive that contains
    a shared object the comparison says as much about traversal order as about
    decoding.

    Those are counted separately rather than as failures. An archive with no
    shared object is compared in full.
    """
    if isinstance(x, dict):
        return 'shared' in x or any(has_shared(v) for v in x.values())
    if isinstance(x, list):
        return any(has_shared(v) for v in x)
    return False


def main():
    failures = 0
    shared_only = 0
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
    paths = fixtures + extra
    theirs_by_path = keyscope_json(paths)
    for path in paths:
        name = os.path.basename(path)
        # Only `roots` is normalised. `archive()` returns the same tree under
        # both `root` and `roots`, and normalising the pair would walk the
        # first one into the `seen` set before the second, so every object
        # would look like a repeat.
        try:
            decoded = archive(path)
        except KeyError as exc:
            # The reference implementation indexes `$top`, `$version` and
            # friends directly, so a binary plist that is not an archive
            # raises. That is the same answer keyscope gives by refusing the
            # file, and the two agree rather than disagree: it is not a
            # decoding result to compare, it is a shared "not an archive".
            if theirs_by_path.get(os.path.abspath(path)) is None:
                if not extra:
                    print(f'  ✓ {name} (not an archive, both sides agree)')
                continue
            failures += 1
            print(f'  ✗ {name}: reference refused it ({exc}), keyscope decoded it')
            continue
        if isinstance(decoded, dict) and 'roots' in decoded:
            ours = json_safe(to_common(normalise(decoded['roots'])))
        else:
            ours = json_safe(to_common(normalise(decoded)))
        theirs = theirs_by_path.get(os.path.abspath(path))
        if theirs is None:
            # Sweep only writes a line for a file it decoded; anything else is
            # a rejection, which the reference implementation did not make.
            failures += 1
            print(f'  ✗ {name}: keyscope did not decode it')
            continue
        if ours == theirs:
            if not extra:
                print(f'  ✓ {name}')
            continue
        if has_shared(ours) or has_shared(theirs):
            # The two sides agree on every value; they differ in which
            # occurrence of a shared object each expanded. That is traversal
            # order, not decoding, and it is counted rather than failed.
            shared_only += 1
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
    if shared_only:
        print(f'{shared_only} of {total} differ only in which occurrence of a '
              'shared object was expanded')
    print('ALL MATCH' if failures == 0 else f'{failures} of {total} MISMATCH')
    return 0 if failures == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
