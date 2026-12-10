# A second implementation, for cross-checking

`reference.py` reads the same files keyscope reads, written independently from
the format description rather than from keyscope's code. Its only job is to be
wrong in *different* ways.

That is the point of having it. The differential test compares keyscope against
`NSKeyedUnarchiver`, which is the strongest oracle available, but it compares
rendered text: a decoder and a renderer that misread the same field the same way
would agree with each other and with nothing else. Comparing against a second
implementation, field by field, closes that gap for the structure of the tree
even though both sides still read the same bytes.

It is a cross-check, not a specification. Where the two disagree, either could
be wrong, and both have been: writing this turned up the UID width rule (`0x80
0x01` is a one-byte UID whose value is 1, so the nibble is a width minus one)
and the integer width rule (the nibble is a width *exponent*, so `0x13` is eight
bytes and not thirteen) — both of which keyscope already had right, and the
reference had wrong.

## Running it

```console
$ python3 scripts/crosscheck.py
  ✓ classes.plist
  ...
ALL MATCH
```

The script decodes every fixture with both implementations and compares the
results as normalised JSON. It is not part of `moon test`, because it needs a
Python interpreter and the MoonBit test runner should not depend on one.
