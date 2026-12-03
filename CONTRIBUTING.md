# Contributing

Bug reports, damaged files that make the decoder misbehave, and pull
requests are welcome. Security problems (crashes, hangs, overflows with a
crafted file) please report privately, see [SECURITY.md](SECURITY.md).

## Ground rules

- **RTL only.** No other libraries, no DLLs, no linked C objects. The units
  use `SysUtils`, `Classes`, `Types`, `Math` and `SyncObjs` and nothing
  else.
- **Delphi and Free Pascal.** Every change must compile with both: Delphi
  (Win32 and Win64) and Free Pascal 3.2 in `{$MODE DELPHIUNICODE}`
  (`./build-fpc.sh`). Generic collections (`TList<T>`, `TDictionary<K,V>`,
  ...) are not used; records go into `TArray<T>`.
- **Untrusted input.** Every length, offset and index read from a file is
  checked before use; nothing may raise out of the public functions, and
  sizes are checked against the limits before allocating. The FPC build
  runs with range, overflow and stack checks on - the decoder must not
  depend on them being off.
- **Bit-exact output.** A change that is not meant to change the decoded
  images must leave them identical. Run the tests below before every pull
  request; if the golden files change, say why.

## Style

- The style of Delphi's own RTL sources (`System.Classes`,
  `System.SysUtils`): `PascalCase`, parameters with an `a` prefix
  (`aData`), fields with `F`.
- Indent with 2 spaces, no tabs.
- Comments, identifiers and messages in English. Messages shown to users
  are `resourcestring`s.
- Comments where something is not obvious, especially references to the
  standard (ISO/IEC 15444-1 annex and clause). Units and public types may
  be documented in more detail.
- Sources are UTF-8 with BOM and CRLF line ends (see `.gitattributes`).

## Tests

Get the conformance data once:

```
git clone --depth 1 https://github.com/uclouvain/openjpeg-data
```

then build with Free Pascal and run all three test runs:

```
./build-fpc.sh
build/JpxTest
build/JpxTest openjpeg-data/input/conformance tests/golden
build/JpxTest -conformance openjpeg-data/input/conformance openjpeg-data/baseline/conformance
```

All of them must end with `ALL TESTS OK`, and `git status tests/golden`
must show no change. The same runs are done by the CI for every push and
pull request. In Delphi open `jpx_pascal.groupproj` and run `JpxTest` with
the same parameters.

New features need a test in `tests/JpxTest.dpr`; a fixed bug in a damaged
file ideally a small test that reproduces it.

Changes to the parsers or to tier 1/2 should also survive a while of
fuzzing (`build/JpxFuzz openjpeg-data/input/conformance -seconds 600`).
