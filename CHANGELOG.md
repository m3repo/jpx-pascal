# Changelog

## Unreleased

- VCL example `examples/vcl/JpxView` and `JpxVcl.pas` (decoded image as
  `TBitmap`: grey, RGB, sYCC, palette).

## 0.9.0 (2026-12-09)

First public version.

- Decodes JPEG 2000 Part 1 codestreams (`.j2k`, `.j2c`) and JP2 files
  (`.jp2`); JPX files as far as they stay within Part 1.
- Passes all 23 class 1 conformance tests of ISO/IEC 15444-4 (profiles 0
  and 1) within the limits of the OpenJPEG test suite; all reversible ones
  bit exact.
- Any number of tiles and components, sub-sampling, 5/3 and 9/7 wavelets,
  RCT/ICT, all progression orders and POC, precincts, PPM/PPT, SOP/EPH, all
  code-block styles, ROI (maxshift), quality layers.
- Decoding at reduced resolution (`ReduceLevels`, `MaxPixels`) and with
  fewer bit-planes (`DropBitPlanes`) for thumbnails.
- Limits for image size and memory, cancelling (`OnCancel`), damaged and
  truncated files decode as far as possible (`jsPartial`).
- Several threads (`Threads`), one worker pool per program; the result is
  the same with any number of threads.
- Structure description of every box, marker segment and field
  (`JpxReadStructure`, `JpxStructureToText`).
- Delphi (Win32, Win64) and Free Pascal, RTL only.
- Delphi runtime package (`packages/jpx_pascal.dpk`) and Lazarus package
  (`packages/jpx_pascal.lpk`); the version is in `JpxVersion`.
- Tests: `JpxTest` (built-in tests, golden structure files, ISO/IEC
  15444-4 conformance) and `JpxFuzz` (damaged files, random options).
- Not supported: Part 2 extensions, HTJ2K (Part 15), precision above 30
  bits, colour conversion (left to the caller).
