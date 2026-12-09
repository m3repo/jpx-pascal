unit Jpx.Decoder;

{ jpx-pascal - a JPEG 2000 decoder in Object Pascal (Delphi and Free Pascal).

  Copyright 2026 Martin Niedergesäß

  Licensed under the Apache License, Version 2.0 (the "License"); you may not
  use this file except in compliance with the License. You may obtain a copy
  of the License at http://www.apache.org/licenses/LICENSE-2.0

  Unless required by applicable law or agreed to in writing, software
  distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
  WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
  License for the specific language governing permissions and limitations
  under the License.

  ---------------------------------------------------------------------------

  Public entry points. None of them raises: every problem ends up in the
  status and the messages.

  - JpxReadInfo: file format boxes and the main header only (cheap).
  - JpxReadStructure: the structure description of the whole input.
  - JpxDecode: pixels. Per tile: tier 2 (packets), tier 1 (code-blocks),
    dequantization (Annex E), inverse wavelet transform (Annex F), inverse
    component transform (Annex G), DC level shift (G.1.2) into the planes.
    Resolution levels can be dropped (reduction): their code-blocks are
    skipped in tier 2 and never reach tier 1. }

{$I jpx.inc}
{$POINTERMATH ON}

// Delphi Win32 computes with the x87 FPU, where every Trunc switches the
// control word twice. The output loop switches it to truncation once and
// uses Round (a single FISTP in that mode) instead.
{$IFNDEF FPC}
  {$IFDEF CPUX86}
    {$DEFINE JPX_X87_TRUNC}
  {$ENDIF}
{$ENDIF}

interface

uses
  {$IFDEF FPC}SysUtils, Classes, Types, Math{$ELSE}System.SysUtils, System.Classes, System.Types,
  System.Math{$ENDIF},
  {$IFDEF FPC}SyncObjs{$ELSE}System.SyncObjs{$ENDIF},
  Jpx.Types, Jpx.Codestream, Jpx.Boxes, Jpx.Tier1, Jpx.Tier2, Jpx.Transform;

const
  { Version of jpx-pascal (major.minor.patch, see CHANGELOG.md). }
  JpxVersion = '0.9.0';

type
  TJpxInfo = record
    FileInfo: TJpxFileInfo;
    Siz: TJpxSiz;
    Cod: TJpxCod;                   // main header COD
    Status: TJpxStatus;
    Messages: TArray<string>;
  end;

  { Decoding options. Always start from TJpxOptions.Default. }
  TJpxOptions = record
    MaxPixels: Int64;          // output size limit, chooses the reduction; 0 = none
    MaxMemory: Int64;          // limit for the output planes, bytes
    ReduceLevels: Integer;     // resolution levels to drop; -1 = from MaxPixels
    { Lowest bit-planes of the detail bands (HL, LH, HH) left undecoded;
      0 = all decoded (the default, bit-exact). Tier 1 stops early, the
      coefficients keep the mid-point of what is known: fine detail gets
      coarser, flat areas (LL) stay exact. For thumbnails - measured at
      thumbnail size: 1 plane about 45 dB PSNR and 5-25 % less decode time,
      2 planes about 39 dB (visible) and 25-45 %. }
    DropBitPlanes: Integer;
    OnCancel: TJpxCancelEvent; // asked between code-blocks, in the calling thread
    { Threads for tier 1 (the code-blocks of a tile are independent), the
      wavelet and the output of large tiles:
      0 = one per processor, at most 8; 1 = only the calling thread. The
      result is the same either way. Free Pascal on Unix needs cthreads in
      the program, otherwise the calling thread works alone. }
    Threads: Integer;
    class function Default: TJpxOptions; static;
  end;

  { One component on its own grid (sub-sampling and reduction applied). }
  TJpxPlane = record
    Width, Height: Integer;
    Dx, Dy: Integer;
    Precision: Integer;        // bits
    Signed: Boolean;
    Data: TArray<Integer>;     // row by row; 0..2^p-1, or signed range
  end;

  TJpxStats = record
    Tiles, Packets, CodeBlocks: Integer;
    CodedBytes: Int64;
    MsHeaders, MsTier2, MsTier1, MsWavelet, MsOutput: Int64;
  end;

  TJpxImage = record
    Width, Height: Integer;    // image area on the (reduced) reference grid
    Reduced: Integer;          // resolution levels dropped
    Planes: TArray<TJpxPlane>;
    FileInfo: TJpxFileInfo;    // colour specification, palette, channels
    Mct: Boolean;              // a component transform was undone
    Status: TJpxStatus;
    Messages: TArray<string>;
    Stats: TJpxStats;
  end;

{ Decodes aData (JP2/JPX file or raw codestream). True = there is an image
  (Status jsOk or jsPartial). Never raises. }
function JpxDecode(const aData: TBytes; const aOptions: TJpxOptions;
  out aImage: TJpxImage): Boolean;

{ Plane values scaled to 8 bit, interleaved, components up-sampled to the
  image grid (nearest neighbour). aComponents = 1..4 first planes; no colour
  conversion, no palette. For examples and tests. The image grid can be far
  larger than the planes (sub-sampling): nil when the result would take more
  than aMaxBytes. }
function JpxToInterleaved8(const aImage: TJpxImage; aComponents: Integer;
  aMaxBytes: Int64 = 512 * 1024 * 1024): TBytes;

function JpxReadInfo(const aData: TBytes; out aInfo: TJpxInfo): Boolean;

function JpxReadStructure(const aData: TBytes; aDepth: TJpxStructureDepth;
  out aNodes: TJpxStructNodes; out aMessages: TArray<string>): Boolean;

{ True when aData starts like a JP2 file or a raw codestream. }
function JpxLooksLikeJpx(const aData: TBytes): Boolean;

var
  { The worker threads (TJpxOptions.Threads) are shared by all decodes of
    the program and end themselves after this many milliseconds without
    work. }
  JpxPoolIdleMs: Integer = 30000;

{ Worker threads alive at the moment (for tests and diagnostics). }
function JpxPoolThreads: Integer;

{ Structure as indented text, one node per line:
  'name @offset +length = value' and, with aWithText, ' -- text'.
  The nodes are in pre-order (parents before their children). }
function JpxStructureToText(const aNodes: TJpxStructNodes; aWithText: Boolean): string;

implementation

function JpxStructureToText(const aNodes: TJpxStructNodes; aWithText: Boolean): string;
var
  Depth: TArray<Integer>;
  I: Integer;
  Sb: TStringBuilder;
begin
  SetLength(Depth, Length(aNodes));
  Sb := TStringBuilder.Create;
  try
    for I := 0 to High(aNodes) do
    begin
      if (aNodes[I].Parent >= 0) and (aNodes[I].Parent < I) then
        Depth[I] := Depth[aNodes[I].Parent] + 1
      else
        Depth[I] := 0;
      Sb.Append(StringOfChar(' ', 2 * Depth[I]));
      Sb.Append(aNodes[I].Name);
      Sb.Append(' @').Append(aNodes[I].Offset).Append(' +').Append(aNodes[I].Length);
      if aNodes[I].Value <> '' then
        Sb.Append(' = ').Append(aNodes[I].Value);
      if aWithText and (aNodes[I].Text <> '') then
        Sb.Append(' -- ').Append(aNodes[I].Text);
      Sb.Append(sLineBreak);
    end;
    Result := Sb.ToString;
  finally
    Sb.Free;
  end;
end;

resourcestring
  SInternal = 'internal error: %s';

function JpxLooksLikeJpx(const aData: TBytes): Boolean;
begin
  Result := ((Length(aData) >= 4) and (aData[0] = $FF) and (aData[1] = $4F) and
    (aData[2] = $FF) and (aData[3] = $51)) or
    ((Length(aData) >= 12) and (aData[0] = 0) and (aData[1] = 0) and (aData[2] = 0) and
    (aData[3] = 12) and (aData[4] = $6A) and (aData[5] = $50) and (aData[6] = $20) and
    (aData[7] = $20));
end;

function JpxReadInfo(const aData: TBytes; out aInfo: TJpxInfo): Boolean;
var
  Cs: TJpxCodestream;
  Msgs: TJpxMessages;
begin
  aInfo := Default(TJpxInfo);
  aInfo.Status := jsError;
  Result := False;
  Cs := TJpxCodestream.Create;
  try
    try
      Result := JpxReadFile(aData, Cs, nil, True, aInfo.FileInfo, Msgs) and Cs.Siz.Defined;
      aInfo.Siz := Cs.Siz;
      aInfo.Cod := Cs.Main.Cod;
      if Result and Cs.Complete then
        aInfo.Status := jsOk
      else if Result then
        aInfo.Status := jsPartial;
    except
      on E: Exception do
      begin
        Msgs.Add(-1, Format(SInternal, [E.Message]));
        Result := False;
        aInfo.Status := jsError;
      end;
    end;
    aInfo.Messages := Msgs.Items;
  finally
    Cs.Free;
  end;
end;

function JpxReadStructure(const aData: TBytes; aDepth: TJpxStructureDepth;
  out aNodes: TJpxStructNodes; out aMessages: TArray<string>): Boolean;
var
  Cs: TJpxCodestream;
  Sb: TJpxStructBuilder;
  Msgs: TJpxMessages;
  Info: TJpxFileInfo;
begin
  aNodes := nil;
  Result := False;
  Cs := TJpxCodestream.Create;
  Sb := TJpxStructBuilder.Create(aDepth <> sdNone);
  try
    try
      Result := JpxReadFile(aData, Cs, Sb, False, Info, Msgs) and Cs.Complete;
    except
      on E: Exception do
        Msgs.Add(-1, Format(SInternal, [E.Message]));
    end;
    aNodes := Sb.ToArray;
    aMessages := Msgs.Items;
  finally
    Sb.Free;
    Cs.Free;
  end;
end;

{ ---- decoding ---------------------------------------------------------------- }

resourcestring
  SErrNoSiz = 'no image header (SIZ)';
  SErrBigImage = 'image coordinates beyond 2^31 are not supported';
  SErrPrecision = 'component %d: %d bit precision is not supported';
  SErrHt = 'HTJ2K block coder (ISO/IEC 15444-15) is not supported';
  SErrMemory = 'image needs %d MB, limit is %d MB';
  SErrBlock = 'tile %d: damaged code-block data';
  SErrOutOfMemory = 'out of memory';

class function TJpxOptions.Default: TJpxOptions;
begin
  Result.MaxPixels := 0;
  Result.MaxMemory := Int64(512) * 1024 * 1024;
  Result.ReduceLevels := -1;
  Result.DropBitPlanes := 0;
  Result.OnCancel := nil;
  Result.Threads := 0;
end;

function Ticks: Int64;
begin
  {$IFDEF FPC}
  Result := Int64(GetTickCount64);
  {$ELSE}
  Result := Int64(TThread.GetTickCount64);
  {$ENDIF}
end;

type
  TDecodeRun = class;

  PJpxBlock = ^TJpxCodeBlock;

  { A code-block to decode, with where its coefficients go. }
  TBlockJob = record
    Blk: PJpxBlock;
    Comp, Orient, NumBps, Style, Roi: Integer;
    Reversible: Boolean;
    HalfDelta: Double;            // irreversible: half the step size
    SrcX, SrcY, CopyW, CopyH: Integer;   // part of the block that is copied
    Dst: PInteger;                // nil = nothing to copy
    Stride: Integer;
  end;

  TWorkKind = (wkBlocks, wkRows, wkCols, wkMct, wkOut);

  { One tile-component on its way out. }
  TOutComp = record
    Buf: PInteger;                // coefficients, W x H; Single for 9/7
    W, H: Integer;
    Rev: Boolean;
    X0, Y0, X1, Y1: Integer;      // part inside the plane
    Dst: PInteger;                // where row 0, column 0 goes
    DstStride: Integer;
    Shift, Lo, Hi: Integer;
    InPlace: Boolean;
  end;

  { A thread of the shared pool. Run is set while it belongs to a decode. }
  TJpxWorker = class(TThread)
  private
    function RetireIfIdle: Boolean;
  protected
    procedure Execute; override;
  public
    Run: TDecodeRun;
    T1: TJpxTier1;
    Temp: TArray<Integer>;        // wavelet scratch space, freed after each decode
    Go, Done: TEvent;
    constructor Create;
    destructor Destroy; override;
  end;

  TJpxWorkers = array of TJpxWorker;

  TDecodeRun = class
  public
    Cs: TJpxCodestream;
    Opt: TJpxOptions;
    Reduce: Integer;
    PlaneX0, PlaneY0: TArray<Integer>;   // origin of each plane on its grid
    Img: ^TJpxImage;
    Msgs: TJpxMessages;
    Partial, Cancelled: Boolean;
    T1: TJpxTier1;
    Jobs: TArray<TBlockJob>;
    JobCount: Integer;
    NextJob: Integer;              // taken with an interlocked increment
    CompDamaged: TArray<Boolean>;  // per component of the current tile
    WorkerFailed: Boolean;
    MainTemp: TArray<Integer>;     // wavelet scratch space of the calling thread
    // the work the threads share (one kind at a time)
    WorkKind: TWorkKind;
    WorkCount: Integer;
    LvBuf: PInteger;               // wavelet level in progress
    LvStride, LvU0, LvV0, LvW, LvH: Integer;
    LvRev: Boolean;
    Out: array of TOutComp;        // per component of the current tile
    OutComp: Integer;
    Pool: TJpxWorkers;             // besides the calling thread
    function CheckCancel: Boolean;
    procedure CollectBlocks(aTile: TJpxTile; aComp: Integer; aBuf: PInteger; aStride: Integer);
    procedure DecodeJob(aT1: TJpxTier1; const aJob: TBlockJob);
    procedure WorkJobs(aT1: TJpxTier1; var aTemp: TArray<Integer>; aMain: Boolean);
    procedure RunWork(aKind: TWorkKind; aCount: Integer; aParallel: Boolean);
    procedure DoRows(aItem: Integer; var aTemp: TArray<Integer>);
    procedure DoCols(aItem: Integer; var aTemp: TArray<Integer>);
    procedure DoMct(aItem: Integer);
    procedure DoOut(aItem: Integer);
    procedure StartPool(aThreads: Integer);
    procedure StopPool;
    procedure DecodeTile(aIndex: Integer);
    procedure AllocPlane(aComp: Integer);
  end;

procedure TDecodeRun.AllocPlane(aComp: Integer);
var
  I: Integer;
  Plane: ^TJpxPlane;
begin
  Plane := @Img.Planes[aComp];
  SetLength(Plane.Data, Plane.Width * Plane.Height);
  if not Plane.Signed then
    // tiles without data stay mid-grey, as after a DC level shift of 0
    for I := 0 to High(Plane.Data) do
      Plane.Data[I] := 1 shl (Plane.Precision - 1);
end;

function TDecodeRun.CheckCancel: Boolean;
var
  C: Boolean;
begin
  if not Cancelled and Assigned(Opt.OnCancel) then
  begin
    C := False;
    Opt.OnCancel(C);
    Cancelled := C;
  end;
  Result := Cancelled;
end;

{ Collects the code-blocks of one tile-component, up to the highest
  resolution kept, as jobs: tier 1 and dequantization (E.1) write straight
  into aBuf (row stride aStride), where resolution r occupies the top left
  corner and its sub-bands lie in quadrants (LL or resolution r - 1 top left,
  HL right of it, LH below, HH bottom right). Reversible: integers;
  irreversible: Single in the same four bytes. }
procedure TDecodeRun.CollectBlocks(aTile: TJpxTile; aComp: Integer; aBuf: PInteger; aStride: Integer);
const
  Gain: array[0..3] of Integer = (0, 1, 1, 2);   // log2 of the sub-band gain (Table E.1)
var
  TC: ^TJpxTileComp;
  Res: ^TJpxResolution;
  Band: ^TJpxBand;
  Blk: PJpxBlock;
  Job: ^TBlockJob;
  R, B, K, NL, StepIdx, Eps, Mu, Mb: Integer;
  ResW, ResH, LW, LH, OX, OY, BW, BH, BX0, BY0, BX1, BY1: Integer;
  Delta: Double;
  Precision: Integer;
begin
  TC := @aTile.Comps[aComp];
  NL := TC.Style.Levels;
  Precision := Cs.Siz.Components[aComp].Precision;
  for R := 0 to NL - Reduce do
  begin
    Res := @TC.Res[R];
    ResW := Res.X1 - Res.X0;
    ResH := Res.Y1 - Res.Y0;
    if R = 0 then
    begin
      LW := 0;
      LH := 0;
    end
    else
    begin
      LW := TC.Res[R - 1].X1 - TC.Res[R - 1].X0;
      LH := TC.Res[R - 1].Y1 - TC.Res[R - 1].Y0;
    end;
    for B := 0 to Res.BandCount - 1 do
    begin
      Band := @Res.Bands[B];
      case Band.Orient of
        JpxBandHL: begin OX := LW; OY := 0; end;
        JpxBandLH: begin OX := 0; OY := LH; end;
        JpxBandHH: begin OX := LW; OY := LH; end;
      else
        OX := 0;
        OY := 0;
      end;
      // the quadrant, clipped to the resolution (it fits, unless the
      // geometry is inconsistent)
      BW := Band.Width;
      if BW > ResW - OX then
        BW := ResW - OX;
      BH := Band.Height;
      if BH > ResH - OY then
        BH := ResH - OY;
      // step size of this sub-band (A.6.4, E.1.1.1)
      if R = 0 then
        StepIdx := 0
      else
        StepIdx := 3 * (R - 1) + B + 1;
      if TC.Quant.Style = 1 then
      begin
        // scalar derived (E-5): exponent grows by one per level
        if Length(TC.Quant.Steps) = 0 then
          Continue;
        Eps := (TC.Quant.Steps[0] shr 11);
        if R > 0 then
          Eps := Eps - (R - 1);
        Mu := TC.Quant.Steps[0] and $7FF;
      end
      else
      begin
        if StepIdx > High(TC.Quant.Steps) then
        begin
          CompDamaged[aComp] := True;
          Continue;
        end;
        Eps := TC.Quant.Steps[StepIdx] shr 11;
        Mu := TC.Quant.Steps[StepIdx] and $7FF;
      end;
      Mb := TC.Quant.GuardBits + Eps - 1;
      Delta := Power(2, Precision + Gain[Band.Orient] - Eps) * (1 + Mu / 2048);
      for K := 0 to High(Band.Blocks) do
      begin
        Blk := @Band.Blocks[K];
        if (Blk.SegCount = 0) or (Blk.X1 <= Blk.X0) or (Blk.Y1 <= Blk.Y0) then
          Continue;
        Inc(Img.Stats.CodeBlocks);
        Inc(Img.Stats.CodedBytes, Blk.DataLen);
        if JobCount = Length(Jobs) then
          SetLength(Jobs, 2 * JobCount + 64);
        Job := @Jobs[JobCount];
        Inc(JobCount);
        Job.Blk := Blk;
        Job.Comp := aComp;
        Job.Orient := Band.Orient;
        Job.NumBps := Mb + TC.Roi - Blk.ZeroBp;
        Job.Style := TC.Style.BlockStyle;
        Job.Roi := TC.Roi;
        Job.Reversible := TC.Style.Reversible;
        Job.HalfDelta := 0.5 * Delta;
        // the block within the clipped quadrant
        BX0 := Blk.X0 - Band.X0;
        BY0 := Blk.Y0 - Band.Y0;
        BX1 := Blk.X1 - Band.X0;
        BY1 := Blk.Y1 - Band.Y0;
        if BX0 < 0 then BX0 := 0;
        if BY0 < 0 then BY0 := 0;
        if BX1 > BW then BX1 := BW;
        if BY1 > BH then BY1 := BH;
        Job.SrcX := BX0 - (Blk.X0 - Band.X0);
        Job.SrcY := BY0 - (Blk.Y0 - Band.Y0);
        Job.CopyW := BX1 - BX0;
        Job.CopyH := BY1 - BY0;
        Job.Stride := aStride;
        if (Job.CopyW > 0) and (Job.CopyH > 0) then
          Job.Dst := aBuf + (OY + BY0) * aStride + OX + BX0
        else
          Job.Dst := nil;
      end;
    end;
  end;
end;

{ One job: tier 1, then dequantization into the tile-component buffer. Runs
  in any thread; jobs write to disjoint parts of the buffers. }
procedure TDecodeRun.DecodeJob(aT1: TJpxTier1; const aJob: TBlockJob);
var
  Blk: PJpxBlock;
  X, Y, V, Roi, Drop: Integer;
  Src, DstI: PInteger;
  DstF: PSingle;
  HalfDelta: Double;
begin
  Blk := aJob.Blk;
  // LL carries the flat areas: always complete, only the details get coarser;
  // with ROI the bit-planes are shifted, there nothing is left out
  if (aJob.Orient = JpxBandLL) or (aJob.Roi <> 0) then
    Drop := 0
  else
    Drop := Opt.DropBitPlanes;
  if not aT1.Decode(PByte(Blk.Data), Blk.DataLen, Blk.Segs, Blk.SegCount,
     Blk.X1 - Blk.X0, Blk.Y1 - Blk.Y0, aJob.Orient, aJob.NumBps, aJob.Style, Drop) then
    CompDamaged[aJob.Comp] := True;
  Blk.Data := nil;
  if aJob.Dst = nil then
    Exit;
  Roi := aJob.Roi;
  HalfDelta := aJob.HalfDelta;
  for Y := 0 to aJob.CopyH - 1 do
  begin
    Src := aT1.Row(aJob.SrcY + Y) + aJob.SrcX;
    DstI := aJob.Dst + Y * aJob.Stride;
    DstF := PSingle(DstI);
    if Roi = 0 then
    begin
      if aJob.Reversible then
        for X := 0 to aJob.CopyW - 1 do
          DstI[X] := Src[X] div 2   // half units, truncated towards 0
      else
        for X := 0 to aJob.CopyW - 1 do
        begin
          V := Src[X];
          if V <> 0 then
            DstF[X] := V * HalfDelta;
        end;
    end
    else
      for X := 0 to aJob.CopyW - 1 do
      begin
        V := Src[X];
        if V = 0 then
          Continue;
        // ROI (Annex H): background coefficients were shifted down
        if Abs(V) >= (1 shl (Roi + 1)) then
        begin
          if V > 0 then
            V := V shr Roi
          else
            V := -((-V) shr Roi);
        end;
        if aJob.Reversible then
          DstI[X] := V div 2
        else
          DstF[X] := V * HalfDelta;
      end;
  end;
end;

{ Takes work items until none is left. The calling thread (aMain) also asks
  OnCancel now and then (during tier 1); the workers only look at
  Cancelled. }
procedure TDecodeRun.WorkJobs(aT1: TJpxTier1; var aTemp: TArray<Integer>; aMain: Boolean);
var
  I: Integer;
begin
  while not Cancelled do
  begin
    {$IFDEF FPC}
    I := InterLockedIncrement(NextJob);
    {$ELSE}
    I := AtomicIncrement(NextJob);
    {$ENDIF}
    if I >= WorkCount then
      Break;
    // before every block: with several workers the calling thread takes only
    // a small share of the blocks, so asking every 32nd of its own blocks
    // meant asking once per image (OnCancel is cheap compared to a block)
    if aMain and (WorkKind = wkBlocks) and CheckCancel then
      Break;
    try
      case WorkKind of
        wkBlocks: DecodeJob(aT1, Jobs[I]);
        wkRows: DoRows(I, aTemp);
        wkCols: DoCols(I, aTemp);
        wkMct: DoMct(I);
        wkOut: DoOut(I);
      end;
    except
      on E: Exception do
      begin
        // out of memory in a worker and the like
        if WorkKind = wkBlocks then
          CompDamaged[Jobs[I].Comp] := True;
        if not aMain then
          WorkerFailed := True
        else
          raise;
      end;
    end;
  end;
end;

{ aCount work items of kind aKind; with aParallel on the workers and the
  calling thread, otherwise in the calling thread alone. }
procedure TDecodeRun.RunWork(aKind: TWorkKind; aCount: Integer; aParallel: Boolean);
var
  I: Integer;
begin
  WorkKind := aKind;
  WorkCount := aCount;
  NextJob := -1;
  WorkerFailed := False;
  if aParallel and (Pool <> nil) and (aCount >= 2) then
  begin
    for I := 0 to High(Pool) do
      Pool[I].Go.SetEvent;
    try
      WorkJobs(T1, MainTemp, True);
    finally
      for I := 0 to High(Pool) do
        Pool[I].Done.WaitFor(INFINITE);
    end;
  end
  else
    WorkJobs(T1, MainTemp, True);
  if WorkerFailed then
    OutOfMemoryError;
end;

const
  // rows, columns per work item of the wavelet and the output; parallel
  // only from ParallelSamples samples on (small tiles: not worth the
  // synchronization)
  RowsPerItem = 32;
  ColsPerItem = 128;
  ParallelSamples = 1 shl 16;

{ Scratch space for the wavelet level in progress; reallocated only when it
  has to grow. }
procedure EnsureTemp(var aTemp: TArray<Integer>; aSize: Integer);
begin
  if Length(aTemp) < aSize then
  begin
    aTemp := nil;
    SetLength(aTemp, aSize);
  end;
end;

procedure TDecodeRun.DoRows(aItem: Integer; var aTemp: TArray<Integer>);
var
  Y0, Y1: Integer;
begin
  EnsureTemp(aTemp, JpxIdwtTempSize(LvW, LvH));
  Y0 := aItem * RowsPerItem;
  Y1 := Y0 + RowsPerItem;
  if Y1 > LvH then
    Y1 := LvH;
  if LvRev then
    JpxIdwt53Rows(LvBuf, LvStride, LvU0, LvW, Y0, Y1, @aTemp[0])
  else
    JpxIdwt97Rows(PSingle(LvBuf), LvStride, LvU0, LvW, Y0, Y1, PSingle(@aTemp[0]));
end;

procedure TDecodeRun.DoCols(aItem: Integer; var aTemp: TArray<Integer>);
var
  X0, X1: Integer;
begin
  EnsureTemp(aTemp, JpxIdwtTempSize(LvW, LvH));
  X0 := aItem * ColsPerItem;
  X1 := X0 + ColsPerItem;
  if X1 > LvW then
    X1 := LvW;
  if LvRev then
    JpxIdwt53Cols(LvBuf, LvStride, LvV0, LvH, X0, X1, @aTemp[0])
  else
    JpxIdwt97Cols(PSingle(LvBuf), LvStride, LvV0, LvH, X0, X1, PSingle(@aTemp[0]));
end;

{ Rows of the inverse component transform (G.2/G.3). }
procedure TDecodeRun.DoMct(aItem: Integer);
var
  First, N: Integer;
begin
  First := aItem * RowsPerItem * Out[0].W;
  N := RowsPerItem * Out[0].W;
  if First + N > Out[0].W * Out[0].H then
    N := Out[0].W * Out[0].H - First;
  if Out[0].Rev then
    JpxInverseRct(Out[0].Buf + First, Out[1].Buf + First, Out[2].Buf + First, N)
  else
    JpxInverseIct(PSingle(Out[0].Buf + First), PSingle(Out[1].Buf + First),
      PSingle(Out[2].Buf + First), N);
end;

{$IFDEF JPX_X87_TRUNC}
{ Loads the x87 control word of the calling thread. System.Set8087CW must
  not be used here: it goes through the global Default8087CW, so two threads
  switching at the same time can load each other's value (and leave the
  global changed for every thread created later). }
procedure LoadFpuCW(aCW: Word);
asm
  push eax
  fldcw [esp]
  pop eax
end;
{$ENDIF}

{ Rows of the DC level shift (G.1.2) with clamping, from the buffer of
  component OutComp into its plane (or in place). }
procedure TDecodeRun.DoOut(aItem: Integer);
var
  O: ^TOutComp;
  X, Y, YA, YB, V, Lo, Hi, Shift: Integer;
  SrcI, Dst: PInteger;
  SrcF: PSingle;
  T, LoF, HiF, Bias: Double;
  {$IFDEF JPX_X87_TRUNC}
  OldCW: Word;
  {$ENDIF}
begin
  O := @Out[OutComp];
  YA := O.Y0 + aItem * RowsPerItem;
  YB := YA + RowsPerItem;
  if YB > O.Y1 then
    YB := O.Y1;
  Lo := O.Lo;
  Hi := O.Hi;
  Shift := O.Shift;
  if O.Rev then
  begin
    for Y := YA to YB - 1 do
    begin
      SrcI := O.Buf + Y * O.W;
      Dst := O.Dst + Y * O.DstStride;
      for X := O.X0 to O.X1 - 1 do
      begin
        V := SrcI[X] + Shift;
        if V < Lo then
          V := Lo
        else if V > Hi then
          V := Hi;
        Dst[X] := V;
      end;
    end;
    Exit;
  end;
  // V = clamp(floor(f + 0.5) + Shift): clamped before rounding, so that
  // garbage values never reach the integer conversion; inside the range
  // t + Bias >= 0, where Trunc is floor (and needs no branch)
  LoF := Lo - Shift;
  HiF := Hi - Shift + 1;
  Bias := Shift - Lo;
  {$IFDEF JPX_X87_TRUNC}
  // rounding control (bits 10-11) = truncate, in this thread; the additions
  // below are exact, so the mode changes nothing but the conversion
  OldCW := Get8087CW;
  LoadFpuCW(OldCW or $0C00);
  try
  {$ENDIF}
  for Y := YA to YB - 1 do
  begin
    SrcF := PSingle(O.Buf + Y * O.W);
    Dst := O.Dst + Y * O.DstStride;
    for X := O.X0 to O.X1 - 1 do
    begin
      T := SrcF[X] + 0.5;
      if T < LoF then
        V := Lo
      else if T >= HiF then
        V := Hi
      else
        {$IFDEF JPX_X87_TRUNC}
        V := Round(T + Bias) + Lo;
        {$ELSE}
        V := Trunc(T + Bias) + Lo;
        {$ENDIF}
      Dst[X] := V;
    end;
  end;
  {$IFDEF JPX_X87_TRUNC}
  finally
    LoadFpuCW(OldCW);
  end;
  {$ENDIF}
end;

{ The shared pool: workers are taken by one decode at a time (a second,
  concurrent decode works alone) and retire after JpxPoolIdleMs without
  work. Everything about the list is guarded by PoolLock. }

var
  PoolLock: TCriticalSection;
  PoolWorkers: TJpxWorkers;
  PoolBusy, PoolShutdown: Boolean;
  PoolLastUse: Int64;

function JpxPoolThreads: Integer;
begin
  PoolLock.Enter;
  try
    Result := Length(PoolWorkers);
  finally
    PoolLock.Leave;
  end;
end;

{ TJpxWorker }

constructor TJpxWorker.Create;
begin
  T1 := TJpxTier1.Create;
  Go := TEvent.Create(nil, False, False, '');
  Done := TEvent.Create(nil, False, False, '');
  inherited Create(False);
end;

destructor TJpxWorker.Destroy;
begin
  if not Finished then
  begin
    Terminate;
    Go.SetEvent;
    WaitFor;
  end;
  Go.Free;
  Done.Free;
  T1.Free;
  inherited;
end;

{ Leaves the pool when nobody used it for JpxPoolIdleMs; the thread then
  ends and frees itself. }
function TJpxWorker.RetireIfIdle: Boolean;
var
  I, N: Integer;
begin
  Result := False;
  PoolLock.Enter;
  try
    if PoolBusy or PoolShutdown or (Ticks - PoolLastUse < JpxPoolIdleMs) then
      Exit;
    N := Length(PoolWorkers);
    for I := 0 to N - 1 do
      if PoolWorkers[I] = Self then
      begin
        PoolWorkers[I] := PoolWorkers[N - 1];
        SetLength(PoolWorkers, N - 1);
        FreeOnTerminate := True;
        Result := True;
        Break;
      end;
  finally
    PoolLock.Leave;
  end;
end;

procedure TJpxWorker.Execute;
var
  Wait: Integer;
begin
  while not Terminated do
  begin
    // look at the idle time at least once a second (it may be changed)
    Wait := JpxPoolIdleMs;
    if Wait > 1000 then
      Wait := 1000;
    if Wait < 10 then
      Wait := 10;
    if Go.WaitFor(Cardinal(Wait)) = wrSignaled then
    begin
      if Terminated then
        Break;
      try
        Run.WorkJobs(T1, Temp, False);
      finally
        Done.SetEvent;
      end;
    end
    else if RetireIfIdle then
      Break;
  end;
end;

{ Number of processors; FPC's TThread.ProcessorCount is 1 on Linux. }
function CountCpus: Integer;
{$IF defined(FPC) and defined(LINUX)}
var
  F: TFileStream;
  Buf: TBytes;
  N, I, Got: Integer;
begin
  Result := 1;
  try
    F := TFileStream.Create('/proc/cpuinfo', fmOpenRead or fmShareDenyNone);
    try
      // files in /proc deliver a page per Read: read until nothing comes
      SetLength(Buf, 1 shl 20);
      N := 0;
      repeat
        Got := F.Read(Buf[N], Length(Buf) - N);
        Inc(N, Got);
      until (Got <= 0) or (N >= Length(Buf));
    finally
      F.Free;
    end;
    Result := 0;
    for I := 0 to N - 10 do
      if ((I = 0) or (Buf[I - 1] = 10)) and (Buf[I] = Ord('p')) and (Buf[I + 1] = Ord('r')) and
         (Buf[I + 2] = Ord('o')) and (Buf[I + 3] = Ord('c')) and (Buf[I + 4] = Ord('e')) and
         (Buf[I + 5] = Ord('s')) and (Buf[I + 6] = Ord('s')) and (Buf[I + 7] = Ord('o')) and
         (Buf[I + 8] = Ord('r')) then
        Inc(Result);
    if Result < 1 then
      Result := 1;
  except
    Result := 1;
  end;
end;
{$ELSE}
begin
  Result := TThread.ProcessorCount;
end;
{$IFEND}

{ False when threads can not be started: FPC on Unix without a thread
  manager (cthreads not in the program) would halt with a run-time error. }
function ThreadsAvailable: Boolean;
{$IF defined(FPC) and defined(UNIX)}
var
  TM: TThreadManager;
begin
  GetThreadManager(TM);
  Result := Assigned(TM.InitManager);
end;
{$ELSE}
begin
  Result := True;
end;
{$IFEND}

var
  CpuCountCache: Integer;

function CpuCount: Integer;
begin
  if CpuCountCache = 0 then
    CpuCountCache := CountCpus;
  Result := CpuCountCache;
end;

{ Takes aThreads - 1 workers from the shared pool (starting what is
  missing). Nothing when threads are not available or another decode has
  the pool: then the calling thread works alone. }
procedure TDecodeRun.StartPool(aThreads: Integer);
var
  I, N: Integer;
begin
  if (aThreads <= 1) or not ThreadsAvailable then
    Exit;
  PoolLock.Enter;
  try
    if PoolBusy or PoolShutdown then
      Exit;
    N := Length(PoolWorkers);
    try
      while Length(PoolWorkers) < aThreads - 1 do
      begin
        SetLength(PoolWorkers, Length(PoolWorkers) + 1);
        PoolWorkers[High(PoolWorkers)] := nil;
        PoolWorkers[High(PoolWorkers)] := TJpxWorker.Create;
      end;
    except
      // no more threads: use those there are
      if (Length(PoolWorkers) > N) and (PoolWorkers[High(PoolWorkers)] = nil) then
        SetLength(PoolWorkers, Length(PoolWorkers) - 1);
    end;
    N := aThreads - 1;
    if N > Length(PoolWorkers) then
      N := Length(PoolWorkers);
    if N = 0 then
      Exit;
    PoolBusy := True;
    SetLength(Pool, N);
    for I := 0 to N - 1 do
    begin
      Pool[I] := PoolWorkers[I];
      Pool[I].Run := Self;
    end;
  finally
    PoolLock.Leave;
  end;
end;

{ Gives the workers back (they keep running, idle) with their scratch
  space freed. }
procedure TDecodeRun.StopPool;
var
  I: Integer;
begin
  if Pool = nil then
    Exit;
  for I := 0 to High(Pool) do
  begin
    Pool[I].Run := nil;
    Pool[I].Temp := nil;
  end;
  Pool := nil;
  PoolLock.Enter;
  try
    PoolBusy := False;
    PoolLastUse := Ticks;
  finally
    PoolLock.Leave;
  end;
end;

{ End of the program: stop the workers that are still there. }
procedure ShutdownPool;
var
  W: TJpxWorkers;
  I: Integer;
begin
  PoolLock.Enter;
  try
    PoolShutdown := True;
    W := PoolWorkers;
    PoolWorkers := nil;
  finally
    PoolLock.Leave;
  end;
  for I := 0 to High(W) do
    W[I].Free;   // Terminate, wake, wait
end;

procedure TDecodeRun.DecodeTile(aIndex: Integer);
var
  Tile: TJpxTile;
  MaxRes: TArray<Integer>;
  C, R, NC, I, W, H, OX, OY: Integer;
  Buf: array of TArray<Integer>;   // per component; Single for 9/7
  Org: array of TPoint;
  Res: ^TJpxResolution;
  Started: Int64;
  Plane: ^TJpxPlane;
  O: ^TOutComp;
  Mct, Par: Boolean;
begin
  NC := Cs.Siz.ComponentCount;
  Tile := TJpxTile.Create(Cs, aIndex);
  try
    SetLength(MaxRes, NC);
    for C := 0 to NC - 1 do
      MaxRes[C] := Cs.CodingStyle(aIndex, C).Levels - Reduce;
    Started := Ticks;
    Tile.Build(MaxRes);
    Tile.ReadPackets(Opt.OnCancel, nil, nil);
    Inc(Img.Stats.MsTier2, Ticks - Started);
    Inc(Img.Stats.Packets, Tile.PacketsRead);
    Inc(Img.Stats.Tiles);
    for I := 0 to Tile.Messages.Count - 1 do
      Msgs.Add(-1, Tile.Messages.Items[I]);
    if Tile.Truncated then
      Partial := True;
    if CheckCancel then
      Exit;

    // tier 1 of all components at once (more jobs for the threads)
    SetLength(Buf, NC);
    SetLength(Org, NC);
    SetLength(Out, NC);
    Started := Ticks;
    JobCount := 0;
    SetLength(CompDamaged, NC);
    for C := 0 to NC - 1 do
    begin
      CompDamaged[C] := False;
      Res := @Tile.Comps[C].Res[MaxRes[C]];
      W := Res.X1 - Res.X0;
      H := Res.Y1 - Res.Y0;
      Out[C] := Default(TOutComp);
      Out[C].W := W;
      Out[C].H := H;
      Out[C].Rev := Tile.Comps[C].Style.Reversible;
      Org[C] := Point(Res.X0, Res.Y0);
      SetLength(Buf[C], W * H);   // zeros: coefficients without data
      if W * H > 0 then
      begin
        Out[C].Buf := @Buf[C][0];
        CollectBlocks(Tile, C, Out[C].Buf, W);
      end;
    end;
    RunWork(wkBlocks, JobCount, True);
    for C := 0 to NC - 1 do
      if CompDamaged[C] then
      begin
        Partial := True;
        Msgs.Add(-1, Format(SErrBlock, [aIndex]));
      end;
    Inc(Img.Stats.MsTier1, Ticks - Started);
    if Cancelled then
      Exit;

    // inverse wavelet transform, level by level: all rows, then all columns
    for C := 0 to NC - 1 do
    begin
      O := @Out[C];
      if O.W * O.H = 0 then
        Continue;
      Started := Ticks;
      LvBuf := O.Buf;
      LvStride := O.W;
      LvRev := O.Rev;
      for R := 1 to MaxRes[C] do
      begin
        Res := @Tile.Comps[C].Res[R];
        LvU0 := Res.X0;
        LvV0 := Res.Y0;
        LvW := Res.X1 - Res.X0;
        LvH := Res.Y1 - Res.Y0;
        if (LvW <= 0) or (LvH <= 0) then
          Continue;
        Par := LvW * LvH >= ParallelSamples;
        RunWork(wkRows, (LvH + RowsPerItem - 1) div RowsPerItem, Par);
        RunWork(wkCols, (LvW + ColsPerItem - 1) div ColsPerItem, Par);
      end;
      Inc(Img.Stats.MsWavelet, Ticks - Started);
    end;

    Started := Ticks;
    // inverse component transform (G.2/G.3) on the first three components
    Mct := (Tile.Cod.Mct = 1) and (NC >= 3) and (Out[0].W = Out[1].W) and
      (Out[0].W = Out[2].W) and (Out[0].H = Out[1].H) and (Out[0].H = Out[2].H) and
      (Out[0].Rev = Out[1].Rev) and (Out[0].Rev = Out[2].Rev) and (Out[0].W * Out[0].H > 0);
    if Mct then
    begin
      Img.Mct := True;
      RunWork(wkMct, (Out[0].H + RowsPerItem - 1) div RowsPerItem,
        Out[0].W * Out[0].H >= ParallelSamples);
    end;

    // DC level shift (G.1.2), clamp, into the planes
    for C := 0 to NC - 1 do
    begin
      O := @Out[C];
      Plane := @Img.Planes[C];
      W := O.W;
      H := O.H;
      OX := Org[C].X - PlaneX0[C];
      OY := Org[C].Y - PlaneY0[C];
      if Plane.Signed then
      begin
        O.Shift := 0;
        O.Lo := -(1 shl (Plane.Precision - 1));
        O.Hi := (1 shl (Plane.Precision - 1)) - 1;
      end
      else
      begin
        O.Shift := 1 shl (Plane.Precision - 1);
        O.Lo := 0;
        O.Hi := Integer((Int64(1) shl Plane.Precision) - 1);
      end;
      // the part of the tile-component inside the plane
      O.Y0 := 0;
      if OY < 0 then
        O.Y0 := -OY;
      O.Y1 := H;
      if OY + O.Y1 > Plane.Height then
        O.Y1 := Plane.Height - OY;
      O.X0 := 0;
      if OX < 0 then
        O.X0 := -OX;
      O.X1 := W;
      if OX + O.X1 > Plane.Width then
        O.X1 := Plane.Width - OX;
      if (O.X1 <= O.X0) or (O.Y1 <= O.Y0) then
        Continue;
      // a tile-component that is the whole plane (one tile): the buffer
      // becomes the plane, converted in place
      O.InPlace := (Plane.Data = nil) and (OX = 0) and (OY = 0) and (W = Plane.Width) and
        (H = Plane.Height);
      if O.InPlace then
      begin
        O.Dst := O.Buf;
        O.DstStride := W;
      end
      else
      begin
        if Plane.Data = nil then
          AllocPlane(C);
        // row y, column x of the tile-component lands here
        O.Dst := PInteger(@Plane.Data[0]) + OY * Plane.Width + OX;
        O.DstStride := Plane.Width;
      end;
      OutComp := C;
      RunWork(wkOut, (O.Y1 - O.Y0 + RowsPerItem - 1) div RowsPerItem,
        (O.X1 - O.X0) * (O.Y1 - O.Y0) >= ParallelSamples);
      if O.InPlace then
        Plane.Data := Buf[C];
    end;
    Inc(Img.Stats.MsOutput, Ticks - Started);
  finally
    Tile.Free;
  end;
end;

function JpxDecode(const aData: TBytes; const aOptions: TJpxOptions;
  out aImage: TJpxImage): Boolean;
var
  Run: TDecodeRun;
  Cs: TJpxCodestream;
  Msgs: TJpxMessages;
  Info: TJpxFileInfo;
  C, T, MinLevels, L, W, H, X0, Y0: Integer;
  Bytes: Int64;
  Started: Int64;
  Comp: TJpxComponentInfo;
begin
  aImage := Default(TJpxImage);
  aImage.Status := jsError;
  Result := False;
  Cs := TJpxCodestream.Create;
  Run := TDecodeRun.Create;
  try
    Run.Cs := Cs;
    Run.Opt := aOptions;
    Run.Img := @aImage;
    try
      Started := Ticks;
      if not JpxReadFile(aData, Cs, nil, False, Info, Msgs) or not Cs.Siz.Defined then
      begin
        if not Cs.Siz.Defined then
          Msgs.Add(-1, SErrNoSiz);
        Exit;
      end;
      aImage.FileInfo := Info;
      aImage.Stats.MsHeaders := Ticks - Started;
      if not Cs.Complete then
        Run.Partial := True;
      if (Cs.Siz.Xsiz > $7FFFFFFF) or (Cs.Siz.Ysiz > $7FFFFFFF) then
      begin
        Msgs.Add(-1, SErrBigImage);
        aImage.Status := jsUnsupported;
        Exit;
      end;
      for C := 0 to Cs.Siz.ComponentCount - 1 do
        if Cs.Siz.Components[C].Precision > 30 then
        begin
          Msgs.Add(-1, Format(SErrPrecision, [C, Cs.Siz.Components[C].Precision]));
          aImage.Status := jsUnsupported;
          Exit;
        end;

      // smallest number of decomposition levels: the reduction can not exceed it
      MinLevels := CJpxMaxLevels;
      for T := 0 to Integer(Cs.Siz.TileCount) - 1 do
        for C := 0 to Cs.Siz.ComponentCount - 1 do
        begin
          if Cs.CodingStyle(T, C).BlockStyle and JpxCbHT <> 0 then
          begin
            Msgs.Add(-1, SErrHt);
            aImage.Status := jsUnsupported;
            Exit;
          end;
          L := Cs.CodingStyle(T, C).Levels;
          if L < MinLevels then
            MinLevels := L;
        end;
      Run.Reduce := aOptions.ReduceLevels;
      if Run.Reduce < 0 then
      begin
        Run.Reduce := 0;
        if aOptions.MaxPixels > 0 then
          while (Run.Reduce < MinLevels) and
            (Int64(JpxCeilDivPow2(Cs.Siz.Width, Run.Reduce)) *
             JpxCeilDivPow2(Cs.Siz.Height, Run.Reduce) > aOptions.MaxPixels) do
            Inc(Run.Reduce);
      end;
      if Run.Reduce > MinLevels then
        Run.Reduce := MinLevels;
      aImage.Reduced := Run.Reduce;
      aImage.Width := JpxCeilDivPow2(Cs.Siz.Xsiz, Run.Reduce) - JpxCeilDivPow2(Cs.Siz.XOsiz, Run.Reduce);
      aImage.Height := JpxCeilDivPow2(Cs.Siz.Ysiz, Run.Reduce) - JpxCeilDivPow2(Cs.Siz.YOsiz, Run.Reduce);

      // output planes (B-12 with the reduction)
      SetLength(aImage.Planes, Cs.Siz.ComponentCount);
      SetLength(Run.PlaneX0, Cs.Siz.ComponentCount);
      SetLength(Run.PlaneY0, Cs.Siz.ComponentCount);
      Bytes := 0;
      for C := 0 to Cs.Siz.ComponentCount - 1 do
      begin
        Comp := Cs.Siz.Components[C];
        X0 := JpxCeilDivPow2(JpxCeilDiv(Cs.Siz.XOsiz, Comp.Dx), Run.Reduce);
        Y0 := JpxCeilDivPow2(JpxCeilDiv(Cs.Siz.YOsiz, Comp.Dy), Run.Reduce);
        W := JpxCeilDivPow2(JpxCeilDiv(Cs.Siz.Xsiz, Comp.Dx), Run.Reduce) - X0;
        H := JpxCeilDivPow2(JpxCeilDiv(Cs.Siz.Ysiz, Comp.Dy), Run.Reduce) - Y0;
        Run.PlaneX0[C] := X0;
        Run.PlaneY0[C] := Y0;
        aImage.Planes[C].Width := W;
        aImage.Planes[C].Height := H;
        aImage.Planes[C].Dx := Comp.Dx;
        aImage.Planes[C].Dy := Comp.Dy;
        aImage.Planes[C].Precision := Comp.Precision;
        aImage.Planes[C].Signed := Comp.Signed;
        Inc(Bytes, Int64(W) * H * SizeOf(Integer));
      end;
      if (aOptions.MaxMemory > 0) and (Bytes > aOptions.MaxMemory) then
      begin
        Msgs.Add(-1, Format(SErrMemory, [Bytes shr 20, aOptions.MaxMemory shr 20]));
        aImage.Status := jsLimit;
        Exit;
      end;
      // the plane data are allocated by the first tile (DecodeTile)

      Run.T1 := TJpxTier1.Create;
      L := aOptions.Threads;
      if L <= 0 then
      begin
        L := CpuCount;
        if L > 8 then
          L := 8;
      end;
      Run.StartPool(L);
      try
        for T := 0 to Integer(Cs.Siz.TileCount) - 1 do
        begin
          if not Cs.Tiles[T].Seen then
          begin
            Run.Partial := True;
            Continue;
          end;
          try
            Run.DecodeTile(T);
          except
            on E: EJpxError do
            begin
              Run.Partial := True;
              Msgs.Add(E.Offset, Format('tile %d: ', [T]) + E.Message);
            end;
          end;
          if Run.CheckCancel then
            Break;
        end;
      finally
        Run.StopPool;
        Run.T1.Free;
      end;
      for C := 0 to Cs.Siz.ComponentCount - 1 do
        if aImage.Planes[C].Data = nil then
          Run.AllocPlane(C);   // no tile at all
      for C := 0 to Run.Msgs.Count - 1 do
        Msgs.Add(-1, Run.Msgs.Items[C]);
      if Run.Cancelled then
      begin
        aImage.Status := jsCancelled;
        aImage.Planes := nil;
      end
      else
      begin
        Result := True;
        if Run.Partial then
          aImage.Status := jsPartial
        else
          aImage.Status := jsOk;
      end;
    except
      on E: EOutOfMemory do
      begin
        Msgs.Add(-1, SErrOutOfMemory);
        aImage.Status := jsLimit;
        aImage.Planes := nil;
        Result := False;
      end;
      on E: Exception do
      begin
        {$IFDEF FPC}
        Msgs.Add(-1, Format(SInternal, [E.Message + ' at ' + BackTraceStrFunc(ExceptAddr)]));
        {$ELSE}
        Msgs.Add(-1, Format(SInternal, [E.Message]));
        {$ENDIF}
        aImage.Status := jsError;
        aImage.Planes := nil;
        Result := False;
      end;
    end;
  finally
    aImage.Messages := Msgs.Items;
    Run.Free;
    Cs.Free;
  end;
end;

function JpxToInterleaved8(const aImage: TJpxImage; aComponents: Integer;
  aMaxBytes: Int64): TBytes;
var
  C, X, Y, SX, SY, V, Bits: Integer;
  Plane: ^TJpxPlane;
  Size: Int64;
begin
  Result := nil;
  if aComponents > Length(aImage.Planes) then
    aComponents := Length(aImage.Planes);
  if (aComponents < 1) or (aImage.Width <= 0) or (aImage.Height <= 0) then
    Exit;
  Size := Int64(aImage.Width) * aImage.Height * aComponents;
  if (Size > aMaxBytes) or (Size > MaxInt) then
    Exit;
  SetLength(Result, Size);
  for C := 0 to aComponents - 1 do
  begin
    Plane := @aImage.Planes[C];
    if (Plane.Width = 0) or (Plane.Height = 0) then
      Continue;
    Bits := Plane.Precision;
    for Y := 0 to aImage.Height - 1 do
    begin
      SY := Int64(Y) * Plane.Height div aImage.Height;
      for X := 0 to aImage.Width - 1 do
      begin
        SX := Int64(X) * Plane.Width div aImage.Width;
        V := Plane.Data[SY * Plane.Width + SX];
        if Plane.Signed then
          V := V + (1 shl (Bits - 1));
        if Bits > 8 then
          V := V shr (Bits - 8)
        else if Bits < 8 then
          V := V * 255 div ((1 shl Bits) - 1);
        if V < 0 then
          V := 0
        else if V > 255 then
          V := 255;
        Result[(Y * aImage.Width + X) * aComponents + C] := V;
      end;
    end;
  end;
end;

initialization
  PoolLock := TCriticalSection.Create;

finalization
  ShutdownPool;
  PoolLock.Free;

end.
