# jpx-pascal

[![CI](https://github.com/m3repo/jpx-pascal/actions/workflows/ci.yml/badge.svg)](https://github.com/m3repo/jpx-pascal/actions/workflows/ci.yml)

A JPEG 2000 decoder in Object Pascal, for Delphi and Free Pascal, with no
dependencies beyond the RTL (`SysUtils`, `Classes`, `Types`, `Math`,
`SyncObjs`). No DLLs, no linked C objects.

The name follows PDF's `JPXDecode` filter, under which JPEG 2000 images
are stored in PDF files.

Written for viewers that open untrusted files: every length and index is
checked, nothing raises out of the public functions, and limits for image
size and memory are enforced before allocating.

**Status (2026-12-03):** decodes JPEG 2000 Part 1 codestreams and JP2 files
and passes all 23 class 1 conformance tests of ISO/IEC 15444-4 (profiles 0
and 1) within the limits of the OpenJPEG test suite; all reversible ones bit
exact. Supported: any number of tiles and components, sub-sampling, 5/3 and
9/7 wavelets, RCT/ICT, all progression orders and POC, precincts, PPM/PPT,
SOP/EPH, all code-block styles (bypass, reset, termination, vertically
causal, segmentation symbols), ROI (maxshift), quality layers, decoding at
reduced resolution. Besides pixels it produces a *structure description*
(offset, length, name, value, explanation of every box, marker segment and
field). Not supported: Part 2 extensions, HTJ2K (Part 15), precision above
30 bits. Colour conversion (palette, sYCC, ICC) is left to the caller:
`TJpxImage.FileInfo` carries what the file says.

Recent additions:

- **Threads:** code-blocks, wavelet, component transform and output are
  spread over a worker pool shared by the whole program; idle workers end
  after 30 s (`JpxPoolIdleMs`). The result is the same with any number of
  threads.
- **`DropBitPlanes`:** leaves the lowest bit-planes of the detail bands
  undecoded - faster, slightly coarser decoding for thumbnails.
- **Cancelling:** `OnCancel` is asked before every code-block, so a
  cancelled decode stops within milliseconds.

## Units

| Unit | Content |
|------|---------|
| `src/Jpx.Types.pas` | status, errors, messages, bounds-checked reader, structure nodes |
| `src/Jpx.Boxes.pas` | JP2/JPX boxes: signature, ftyp, jp2h (ihdr, bpcc, colr, pclr, cmap, cdef, res), jp2c |
| `src/Jpx.Codestream.pas` | codestream markers (SIZ, COD/COC, QCD/QCC, RGN, POC, PPM/PPT, PLT/PLM, TLM, CRG, COM, SOT/SOD, EOC), tile-parts, coding parameters |
| `src/Jpx.Mq.pas` | MQ arithmetic decoder and raw (bypass) reader (Annex C, D.6) |
| `src/Jpx.Tier1.pas` | code-block decoding (Annex D) |
| `src/Jpx.Tier2.pas` | tile geometry, tag trees, packets, progression orders (Annex B) |
| `src/Jpx.Transform.pas` | inverse wavelet transforms, RCT/ICT (Annexes F, G) |
| `src/Jpx.Decoder.pas` | entry points: `JpxDecode`, `JpxReadInfo`, `JpxReadStructure`, `JpxStructureToText` |
| `src/jpx.inc` | compiler switches |

## Use

```pascal
uses Jpx.Types, Jpx.Decoder;

var
  Info: TJpxInfo;
  Nodes: TJpxStructNodes;
  Msgs: TArray<string>;
  Opt: TJpxOptions;
  Img: TJpxImage;
begin
  if JpxReadInfo(Data, Info) then
    Writeln(Info.Siz.Width, ' x ', Info.Siz.Height);
  JpxReadStructure(Data, sdMarkers, Nodes, Msgs);
  Write(JpxStructureToText(Nodes, True));

  Opt := TJpxOptions.Default;
  Opt.MaxPixels := 4000000;            // drop resolution levels above that
  if JpxDecode(Data, Opt, Img) then    // Img.Planes[c].Data, Img.Status
    ...
end;
```

`JpxDecode` returns True when there is an image: `Img.Status` is `jsOk`, or
`jsPartial` for damaged or truncated data (what could be decoded is there,
`Img.Messages` says what was wrong). Otherwise the status is `jsCancelled`,
`jsUnsupported`, `jsLimit` or `jsError`.

`examples/jpxinfo.dpr` prints the structure of a file (`jpxinfo <file> [-t]`)
or decodes it (`-o out.pgm|out.ppm|out.pgx`; PGX writes every component in
its own bit depth, as the ISO references). `-r <levels>` drops resolution
levels, `-j <threads>` sets the threads, `-b <planes>` drops bit-planes.

`examples/vcl/JpxView.dpr` (Delphi, VCL) shows a file in a window;
`examples/vcl/JpxVcl.pas` turns a decoded image into a `TBitmap` (grey, RGB,
sYCC and palette images) and can be used on its own:

```pascal
Bmp := JpxDecodeBitmap(Data, TJpxOptions.Default, Img);   // nil: see Img.Status
```

## Options

Always start from `TJpxOptions.Default`.

| Field | Default | Meaning |
|-------|---------|---------|
| `MaxPixels` | 0 (none) | Output size limit. Resolution levels are dropped (never decoded) until the image fits or no level is left to drop. |
| `MaxMemory` | 512 MB | Limit for the output planes, bytes; 0 = none. A larger image ends with `jsLimit` before the planes are allocated. |
| `ReduceLevels` | -1 | Resolution levels to drop; -1 = chosen from `MaxPixels`. |
| `DropBitPlanes` | 0 | Lowest bit-planes of the detail bands (HL, LH, HH) left undecoded; 0 = bit exact. Meant for thumbnails: 1 plane is about 45 dB PSNR at thumbnail size and 5-25 % faster, 2 planes about 39 dB and 25-45 % faster. |
| `OnCancel` | nil | `procedure(var aCancel: Boolean) of object`, asked before every code-block in the calling thread. Setting `aCancel` ends the decode with `jsCancelled`. |
| `Threads` | 0 | 0 = one per processor, at most 8; 1 = only the calling thread. |

Global: `JpxPoolIdleMs` (default 30000) - worker threads end after this many
milliseconds without work and are started again when needed.
`JpxPoolThreads` returns the number of workers alive.

The pool belongs to the program: a decode takes it for its duration; a second
decode running at the same time works in its own thread alone. Programs
decoding many small images in parallel (thumbnails) do better with
`Threads = 1`.

## Speed

Milliseconds for a full decode (headers, tier 2, tier 1, wavelet, output),
best of 3; r1 = one resolution level dropped. Free Pascal 3.2 `-O3` without
checks on Linux (WSL), Delphi 12 Win32 Release, a 12-thread processor
(8 worker threads).

| Image | FPC 1 thread | FPC 8 threads | FPC 8 threads, r1 | Delphi 1 thread | Delphi 8 threads |
|-------|-------------:|--------------:|------------------:|----------------:|-----------------:|
| Scanned page, 2572 x 3250 grey, 9/7 | 263 | 66 | 29 | 256 | 126 |
| Photo, 2886 x 4042 RGB, 9/7 | 487 | 204 | 48 | 567 | 262 |
| Catalogue image, 1247 x 1761, 35 tiles | 281 | 169 | 63 | 286 | - |
| `p0_07`, 2048 x 2048 x 3, 12 bit, 256 tiles, 5/3 | 2927 | 672 | 255 | 2585 | 888 |

About 80 % of the time is tier 1 (the MQ decoder, not vectorisable), 13 %
the wavelet.

## Build

**Delphi:** open `jpx_pascal.groupproj` (`tests/JpxTest.dproj` and
`examples/jpxinfo.dproj`). In your own projects add `src` to the search
path (it holds `jpx.inc` too) or add the units to the project. Tested with
Delphi 12, Win32 and Win64.

**Free Pascal** (Linux/WSL): `./build-fpc.sh [out dir]` builds `jpxinfo`,
`JpxTest` and `JpxFuzz` into `build/` with range, overflow and stack checks
on (`-Cr -Co -Ct`); the decoder must not depend on them being off. The units need
`{$MODE DELPHIUNICODE}`, which `jpx.inc` sets. Under Unix put `cthreads`
first in the program's uses clause, otherwise the decoder works in the
calling thread only:

```pascal
uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  ...
```

**Packages:** `packages/jpx_pascal.dpk` is a Delphi runtime package
(`{$LIBSUFFIX AUTO}`, so the BPL carries the Delphi version, e.g.
`jpx_pascal290.bpl` for Delphi 12); `packages/jpx_pascal.lpk` is the same
for Lazarus. Neither has a design-time part: there are no components to
install, only units to use.

## Test

```
build/JpxTest                                  # built-in tests
build/JpxTest <dir> tests/golden [-update]     # all JPEG 2000 files in <dir>
build/JpxTest -conformance <input> <baseline>  # ISO/IEC 15444-4, class 1
```

Add `-pause` to wait for Enter at the end (for runs from the IDE). The exit
code is 0 when all tests passed.

The conformance files are not part of this repository. They come from
[openjpeg-data](https://github.com/uclouvain/openjpeg-data):

```
git clone --depth 1 https://github.com/uclouvain/openjpeg-data
build/JpxTest openjpeg-data/input/conformance tests/golden
build/JpxTest -conformance openjpeg-data/input/conformance openjpeg-data/baseline/conformance
```

With a directory every file is read, its structure compared with
`tests/golden/<name>.txt`, decoded with 1 and with 4 threads (the images must
be equal), and truncated and corrupted a few hundred times to check that
nothing raises or hangs. `-conformance` decodes p0_01..p0_16 and
p1_01..p1_07 and compares every component with the class 1 reference within
the peak error and MSE limits of the OpenJPEG test suite.

`tests/compare.py` compares decoded PGX/PGM/PPM files with references.

`tests/JpxFuzz` damages the files at random (bit flips, extreme values in
length and size fields, truncation, moved and repeated chunks, parts of two
files joined) and runs every public function on them with random options,
for as long as it is told to:

```
build/JpxFuzz openjpeg-data/input/conformance -seconds 3600 [-seed n]
```

An exception, an image with wrong plane sizes or samples outside their
range, or a case slower than 20 s is saved to `fuzz-out/` with the command
that repeats it (`-seed n -case n`). The CI runs it for two minutes on
every push.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md); security problems please report
privately, see [SECURITY.md](SECURITY.md). Changes per version:
[CHANGELOG.md](CHANGELOG.md).

## Licence

Apache License 2.0, see `LICENSE`. Parts are derived from pdf.js
(`src/core/jpx.js`, Copyright 2012 Mozilla Foundation, Apache 2.0); see
`NOTICE`.
