unit Jpx.Tier1;

{ ProDelphi: this unit is not measured. Its inner loops are too fine-grained -
  the instrumentation would cost more than the code and switches off
  optimization and inlining for the whole unit. }
{$IF DEFINED(PROFILE)}{$UNDEF PROFILE}{$OPTIMIZATION ON}{$INLINE ON}{$IFEND}

{ jpx-pascal - a JPEG 2000 decoder in Object Pascal (Delphi and Free Pascal).

  Copyright 2026 Martin Niedergesäß
  Portions derived from pdf.js, src/core/jpx.js (tag v4.1.392, commit
  fcb76a78ddbbbb3b23d95b5866f0af3ccf834c7e), Copyright 2012 Mozilla
  Foundation; translated to Object Pascal and modified.

  Licensed under the Apache License, Version 2.0 (the "License"); you may not
  use this file except in compliance with the License. You may obtain a copy
  of the License at http://www.apache.org/licenses/LICENSE-2.0

  Unless required by applicable law or agreed to in writing, software
  distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
  WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
  License for the specific language governing permissions and limitations
  under the License.

  ---------------------------------------------------------------------------

  Tier 1: decoding of one code-block (ISO/IEC 15444-1 Annex D). Three passes
  per bit-plane (significance propagation, magnitude refinement, cleanup)
  over stripes of four rows, 19 contexts, run-length mode in the cleanup
  pass. Code-block styles (Table A.19): selective arithmetic coding bypass,
  context reset, termination on each pass, vertically causal context,
  predictable termination (decodes like normal termination) and
  segmentation symbols. Unlike pdf.js all of them are supported.

  Magnitudes are kept in half units: a coefficient that becomes significant
  in bit-plane p gets 3 * 2^p (= 1.5 * 2^p, the middle of its interval), a
  refinement bit in plane p adds or subtracts 2^p. Fully decoded, the true
  magnitude is Magnitude shr 1; truncated, Magnitude / 2 is the usual
  mid-point reconstruction. The values are stored with their sign.

  Speed: each coefficient keeps the significance of its eight neighbours and
  the signs of the four direct ones in its own flag word, updated when a
  coefficient becomes significant. Contexts then come from tables indexed by
  the flag word, and a stripe column whose four flag words are all zero is
  skipped by the significance pass at once. }

{$I jpx.inc}
{$POINTERMATH ON}

interface

uses
  Jpx.Mq;

const
  // Sub-band orientation (B.5)
  JpxBandLL = 0; JpxBandHL = 1; JpxBandLH = 2; JpxBandHH = 3;

  CJpxMaxBitPlanes = 30;   // half units need one bit more; Integer holds 31

type
  { A codeword segment of the code-block data: the bytes of several passes
    that are decoded without restarting the arithmetic decoder. }
  TJpxSegment = record
    Start: Integer;       // in the code-block data
    Length: Integer;
    Passes: Integer;      // coding passes in this segment
    MaxPasses: Integer;   // how many it may hold (Tier 2 bookkeeping)
  end;

  TJpxTier1 = class
  private const
    // (in the interface: inline methods use them)
    // flag word of a coefficient: neighbour significance (bits 0-7), signs of
    // the direct neighbours (8-11, set together with their significance), own
    // state (12-15)
    NbNW = $0001; NbN = $0002; NbNE = $0004; NbW = $0008;
    NbE = $0010; NbSW = $0020; NbS = $0040; NbSE = $0080;
    SgN = $0100; SgW = $0200; SgE = $0400; SgS = $0800;
    FlagSig = $1000;       // significant
    FlagNeg = $2000;       // sign: negative
    FlagVisit = $4000;     // coded in the significance pass of the current bit-plane
    FlagRefined = $8000;   // refined at least once
    NbAll = $00FF;
    // vertically causal: the last row of a stripe does not see the row below
    NbCausal = not (NbSW or NbS or NbSE or SgS);
  private class var
    // sign coding: (context shl 1) or XOR bit, by the low twelve flag bits
    ScLut: array[0..4095] of Byte;
  private
    FW, FH, FStride: Integer;
    FFlags: TArray<Word>;        // (W + 2) x (H + 2), with a border
    FMag: TArray<Integer>;       // W x H, signed magnitudes in half units
    FCtx: array[0..18] of Byte;
    FMq: TJpxMqDecoder;
    FRaw: Boolean;               // current pass uses the raw (bypass) reader
    FOrient: Integer;
    FVertical: Boolean;
    procedure ResetContexts;
    procedure SetSignificant(aF: Integer; aNegative: Boolean); inline;
    function DecodeSign(aFlags: Integer): Integer; inline;
    procedure SignificancePass(aBp: Integer);
    procedure RefinementPass(aBp: Integer);
    procedure CleanupPass(aBp: Integer);
  public
    { Decodes a code-block of aW x aH coefficients. aNumBps = bit-planes to
      decode (Mb minus zero bit-planes, plus ROI shift); aPasses = number of
      coding passes in all segments. Returns False when the data were
      damaged (wrong segmentation symbol, too many passes); what was
      decoded until then is kept. aDropBps > 0 stops before bit-plane
      aDropBps - 1: the lowest bit-planes stay undecoded, the coefficients
      keep the mid-point of what is known (not bit-exact, for previews). }
    function Decode(aData: PByte; aDataLength: Integer; const aSegs: TArray<TJpxSegment>;
      aSegCount, aW, aH, aOrient, aNumBps, aStyle: Integer; aDropBps: Integer = 0): Boolean;
    { Signed magnitude in half units of coefficient (x, y). }
    function Value(aX, aY: Integer): Integer; inline;
    { The aW values of row aY (0 <= aY < Height), as Value. }
    function Row(aY: Integer): PInteger; inline;
    property Width: Integer read FW;
    property Height: Integer read FH;
  end;

implementation

uses
  Jpx.Codestream;

const
  CtxRun = 17;
  CtxUniform = 18;


var
  // zero-coding context by orientation and the eight neighbour bits
  ZcLut: array[0..3, 0..255] of Byte;

procedure InitTables;
var
  O, N, H, V, D, A, B, HV, L, HC, VC: Integer;

  function Bit(aMask: Integer): Integer;
  begin
    if N and aMask <> 0 then
      Result := 1
    else
      Result := 0;
  end;

  function Contribution(aSig, aSign: Integer): Integer;
  begin
    if N and aSig = 0 then
      Result := 0
    else if N and aSign <> 0 then
      Result := -1
    else
      Result := 1;
  end;

const
  // Table D.3 by (H + 1) * 3 + (V + 1): context label, XOR bit
  //          V=-1      V=0       V=1
  // H=-1:   13/1      12/1      11/1
  // H= 0:   10/1       9/0      10/0
  // H= 1:   11/0      12/0      13/0
  ScCtx: array[0..8] of Byte = (13, 12, 11, 10, 9, 10, 11, 12, 13);
  ScXor: array[0..8] of Byte = (1, 1, 1, 1, 0, 0, 0, 0, 0);
begin
  for O := 0 to 3 do
    for N := 0 to 255 do
    begin
      H := Bit(TJpxTier1.NbW) + Bit(TJpxTier1.NbE);
      V := Bit(TJpxTier1.NbN) + Bit(TJpxTier1.NbS);
      D := Bit(TJpxTier1.NbNW) + Bit(TJpxTier1.NbNE) + Bit(TJpxTier1.NbSW) + Bit(TJpxTier1.NbSE);
      if O = JpxBandHH then
      begin
        HV := H + V;
        if D >= 3 then L := 8
        else if D = 2 then
        begin
          if HV >= 1 then L := 7 else L := 6;
        end
        else if D = 1 then
        begin
          if HV >= 2 then L := 5 else if HV = 1 then L := 4 else L := 3;
        end
        else if HV >= 2 then L := 2
        else if HV = 1 then L := 1
        else L := 0;
      end
      else
      begin
        // Table D.1: LL and LH as written, HL with H and V exchanged
        if O = JpxBandHL then
        begin
          A := V;
          B := H;
        end
        else
        begin
          A := H;
          B := V;
        end;
        if A = 2 then L := 8
        else if A = 1 then
        begin
          if B >= 1 then L := 7 else if D >= 1 then L := 6 else L := 5;
        end
        else if B = 2 then L := 4
        else if B = 1 then L := 3
        else if D >= 2 then L := 2
        else if D = 1 then L := 1
        else L := 0;
      end;
      ZcLut[O, N] := L;
    end;
  for N := 0 to 4095 do
  begin
    HC := Contribution(TJpxTier1.NbW, TJpxTier1.SgW) + Contribution(TJpxTier1.NbE, TJpxTier1.SgE);
    VC := Contribution(TJpxTier1.NbN, TJpxTier1.SgN) + Contribution(TJpxTier1.NbS, TJpxTier1.SgS);
    if HC > 1 then HC := 1 else if HC < -1 then HC := -1;
    if VC > 1 then VC := 1 else if VC < -1 then VC := -1;
    L := (HC + 1) * 3 + (VC + 1);
    TJpxTier1.ScLut[N] := (ScCtx[L] shl 1) or ScXor[L];
  end;
end;

{ TJpxTier1 }

procedure TJpxTier1.ResetContexts;
var
  I: Integer;
begin
  // Table D.7: all states 0, except context 0 (state 4), run-length (3)
  // and uniform (46)
  for I := 0 to High(FCtx) do
    FCtx[I] := 0;
  FCtx[0] := 4 shl 1;
  FCtx[CtxRun] := 3 shl 1;
  FCtx[CtxUniform] := 46 shl 1;
end;

procedure TJpxTier1.SetSignificant(aF: Integer; aNegative: Boolean);
var
  P: PWord;
  S: Integer;
begin
  // the coefficient itself and what its eight neighbours see of it
  P := @FFlags[aF];
  S := FStride;
  if aNegative then
  begin
    P^ := P^ or (FlagSig or FlagNeg);
    P[-S] := P[-S] or (NbS or SgS);
    P[-1] := P[-1] or (NbE or SgE);
    P[1] := P[1] or (NbW or SgW);
    P[S] := P[S] or (NbN or SgN);
  end
  else
  begin
    P^ := P^ or FlagSig;
    P[-S] := P[-S] or NbS;
    P[-1] := P[-1] or NbE;
    P[1] := P[1] or NbW;
    P[S] := P[S] or NbN;
  end;
  P[-S - 1] := P[-S - 1] or NbSE;
  P[-S + 1] := P[-S + 1] or NbSW;
  P[S - 1] := P[S - 1] or NbNE;
  P[S + 1] := P[S + 1] or NbNW;
end;

function TJpxTier1.DecodeSign(aFlags: Integer): Integer;
var
  L: Integer;
begin
  if FRaw then
    Exit(FMq.RawDecode);
  L := ScLut[aFlags and $0FFF];
  Result := FMq.Decode(FCtx[L shr 1]) xor (L and 1);
end;

procedure TJpxTier1.SignificancePass(aBp: Integer);
var
  Y0, X, R, Rows, F, S, W, Fl, Half, Bit: Integer;
  P: PWord;
  M: PInteger;
  Zc, Cx: PByte;
  Raw, Vert: Boolean;
begin
  S := FStride;
  W := FW;
  P := @FFlags[0];
  Zc := @ZcLut[FOrient, 0];
  Cx := @FCtx[0];
  Raw := FRaw;
  Vert := FVertical;
  Half := 3 shl aBp;
  Y0 := 0;
  while Y0 < FH do
  begin
    Rows := FH - Y0;
    if Rows > 4 then
      Rows := 4;
    for X := 0 to W - 1 do
    begin
      F := (Y0 + 1) * S + X + 1;
      if Rows = 4 then
      begin
        // nothing significant in and around the column, or all four
        // significant already: nothing to code
        if (P[F] or P[F + S] or P[F + 2 * S] or P[F + 3 * S]) = 0 then
          Continue;
        if (P[F] and P[F + S] and P[F + 2 * S] and P[F + 3 * S]) and FlagSig <> 0 then
          Continue;
      end;
      M := @FMag[Y0 * W + X];
      for R := 0 to Rows - 1 do
      begin
        Fl := P[F];
        if (Fl and FlagSig = 0) and (Fl and NbAll <> 0) then
        begin
          if Vert and (R = 3) then
            Fl := Fl and NbCausal;
          if Fl and NbAll <> 0 then
          begin
            if Raw then
              Bit := FMq.RawDecode
            else
              Bit := FMq.Decode(Cx[Zc[Fl and NbAll]]);
            if Bit <> 0 then
            begin
              if DecodeSign(Fl) <> 0 then
              begin
                SetSignificant(F, True);
                M^ := -Half;
              end
              else
              begin
                SetSignificant(F, False);
                M^ := Half;
              end;
            end;
            P[F] := P[F] or FlagVisit;
          end;
        end;
        Inc(F, S);
        Inc(M, W);
      end;
    end;
    Inc(Y0, 4);
  end;
end;

procedure TJpxTier1.RefinementPass(aBp: Integer);
var
  Y0, X, R, Rows, F, S, W, Fl, Ctx, D, Bit: Integer;
  P: PWord;
  M: PInteger;
  Cx: PByte;
  Raw, Vert: Boolean;
begin
  S := FStride;
  W := FW;
  P := @FFlags[0];
  Cx := @FCtx[0];
  Raw := FRaw;
  Vert := FVertical;
  D := 1 shl aBp;
  Y0 := 0;
  while Y0 < FH do
  begin
    Rows := FH - Y0;
    if Rows > 4 then
      Rows := 4;
    for X := 0 to W - 1 do
    begin
      F := (Y0 + 1) * S + X + 1;
      if (Rows = 4) and ((P[F] or P[F + S] or P[F + 2 * S] or P[F + 3 * S]) and FlagSig = 0) then
        Continue;
      M := @FMag[Y0 * W + X];
      for R := 0 to Rows - 1 do
      begin
        Fl := P[F];
        if Fl and (FlagSig or FlagVisit) = FlagSig then
        begin
          if Fl and FlagRefined <> 0 then
            Ctx := 16
          else
          begin
            if Vert and (R = 3) then
              Fl := Fl and NbCausal;
            if Fl and NbAll <> 0 then
              Ctx := 15
            else
              Ctx := 14;
          end;
          if Raw then
            Bit := FMq.RawDecode
          else
            Bit := FMq.Decode(Cx[Ctx]);
          // the magnitude grows with a 1-bit; the value carries the sign
          if (Bit <> 0) = (M^ > 0) then
            Inc(M^, D)
          else
            Dec(M^, D);
          P[F] := P[F] or FlagRefined;
        end;
        Inc(F, S);
        Inc(M, W);
      end;
    end;
    Inc(Y0, 4);
  end;
end;

procedure TJpxTier1.CleanupPass(aBp: Integer);
var
  Y0, X, R, Rows, F, S, W, Fl, Half, Start, Last: Integer;
  P: PWord;
  M: PInteger;
  Zc, Cx: PByte;
  Vert: Boolean;

  procedure Significant(aF, aFl: Integer; aM: PInteger);
  begin
    if DecodeSign(aFl) <> 0 then
    begin
      SetSignificant(aF, True);
      aM^ := -Half;
    end
    else
    begin
      SetSignificant(aF, False);
      aM^ := Half;
    end;
  end;

begin
  S := FStride;
  W := FW;
  P := @FFlags[0];
  Zc := @ZcLut[FOrient, 0];
  Cx := @FCtx[0];
  Vert := FVertical;
  Half := 3 shl aBp;
  // what the last row of a stripe must not have for the run-length mode
  if Vert then
    Last := FlagSig or FlagVisit or (NbAll and NbCausal)
  else
    Last := FlagSig or FlagVisit or NbAll;
  Y0 := 0;
  while Y0 < FH do
  begin
    Rows := FH - Y0;
    if Rows > 4 then
      Rows := 4;
    for X := 0 to W - 1 do
    begin
      F := (Y0 + 1) * S + X + 1;
      Start := 0;
      if Rows = 4 then
      begin
        // all four significant: nothing to code, only the visit marks go
        if (P[F] and P[F + S] and P[F + 2 * S] and P[F + 3 * S]) and FlagSig <> 0 then
        begin
          P[F] := P[F] and not FlagVisit;
          P[F + S] := P[F + S] and not FlagVisit;
          P[F + 2 * S] := P[F + 2 * S] and not FlagVisit;
          P[F + 3 * S] := P[F + 3 * S] and not FlagVisit;
          Continue;
        end;
        // run-length mode: nothing significant or visited, all four with
        // zero context
        if ((P[F] or P[F + S] or P[F + 2 * S]) and (FlagSig or FlagVisit or NbAll) = 0) and
           (P[F + 3 * S] and Last = 0) then
        begin
          if FMq.Decode(Cx[CtxRun]) = 0 then
            Continue;   // all four stay insignificant
          R := FMq.Decode(Cx[CtxUniform]) shl 1;
          R := R or FMq.Decode(Cx[CtxUniform]);
          Fl := P[F + R * S];
          if Vert and (R = 3) then
            Fl := Fl and NbCausal;
          Significant(F + R * S, Fl, @FMag[(Y0 + R) * W + X]);
          Start := R + 1;
        end;
      end;
      Inc(F, Start * S);
      M := PInteger(@FMag[0]) + (Y0 + Start) * W + X;   // may point past the end when Start = 4
      for R := Start to Rows - 1 do
      begin
        Fl := P[F];
        if Fl and FlagVisit <> 0 then
          P[F] := Fl and not FlagVisit
        else if Fl and FlagSig = 0 then
        begin
          if Vert and (R = 3) then
            Fl := Fl and NbCausal;
          if FMq.Decode(Cx[Zc[Fl and NbAll]]) <> 0 then
            Significant(F, Fl, M);
        end;
        Inc(F, S);
        Inc(M, W);
      end;
    end;
    Inc(Y0, 4);
  end;
end;

function TJpxTier1.Decode(aData: PByte; aDataLength: Integer; const aSegs: TArray<TJpxSegment>;
  aSegCount, aW, aH, aOrient, aNumBps, aStyle, aDropBps: Integer): Boolean;
var
  I, Pass, PassType, Bp, Seg, LeftInSeg, Total: Integer;
  Bypass: Boolean;
  P: PByte;
  Len: Integer;
begin
  Result := True;
  FW := aW;
  FH := aH;
  FStride := aW + 2;
  FOrient := aOrient;
  FVertical := aStyle and JpxCbVertical <> 0;
  Bypass := aStyle and JpxCbBypass <> 0;
  SetLength(FFlags, FStride * (aH + 2));
  FillChar(FFlags[0], Length(FFlags) * SizeOf(Word), 0);
  SetLength(FMag, aW * aH);
  if Length(FMag) > 0 then
    FillChar(FMag[0], Length(FMag) * SizeOf(Integer), 0);
  ResetContexts;
  if (aNumBps <= 0) or (aSegCount = 0) then
    Exit;
  if aNumBps > CJpxMaxBitPlanes then
    Exit(False);
  Total := 0;
  for I := 0 to aSegCount - 1 do
    Inc(Total, aSegs[I].Passes);

  Seg := -1;
  LeftInSeg := 0;
  for Pass := 0 to Total - 1 do
  begin
    PassType := (Pass + 2) mod 3;          // 0 significance, 1 refinement, 2 cleanup
    Bp := aNumBps - 1 - (Pass + 2) div 3;
    if Bp < 0 then
      Exit(False);                         // more passes than bit-planes
    if Bp < aDropBps then
      Exit;                                // the rest is left out on purpose
    while LeftInSeg = 0 do
    begin
      Inc(Seg);
      if Seg >= aSegCount then
        Exit;
      LeftInSeg := aSegs[Seg].Passes;
      // segment bytes, clipped to the data (damaged lengths)
      Len := aSegs[Seg].Length;
      if (aSegs[Seg].Start < 0) or (aSegs[Seg].Start > aDataLength) then
        Len := 0
      else if aSegs[Seg].Start + Len > aDataLength then
        Len := aDataLength - aSegs[Seg].Start;
      if Len > 0 then
        P := aData + aSegs[Seg].Start
      else
        P := nil;
      // bypass: after the first four bit-planes, significance and refinement
      // passes are raw (D.6)
      FRaw := Bypass and (Pass >= 10) and (PassType <> 2);
      if FRaw then
        FMq.RawInit(P, Len)
      else
        FMq.Init(P, Len);
    end;
    case PassType of
      0: SignificancePass(Bp);
      1: RefinementPass(Bp);
    else
      begin
        CleanupPass(Bp);
        if aStyle and JpxCbSegSymbol <> 0 then
        begin
          I := FMq.Decode(FCtx[CtxUniform]) shl 3;
          I := I or (FMq.Decode(FCtx[CtxUniform]) shl 2);
          I := I or (FMq.Decode(FCtx[CtxUniform]) shl 1);
          I := I or FMq.Decode(FCtx[CtxUniform]);
          if I <> $A then
            Result := False;
        end;
      end;
    end;
    if aStyle and JpxCbReset <> 0 then
      ResetContexts;
    Dec(LeftInSeg);
  end;
end;

function TJpxTier1.Value(aX, aY: Integer): Integer;
begin
  Result := FMag[aY * FW + aX];
end;

function TJpxTier1.Row(aY: Integer): PInteger;
begin
  Result := @FMag[aY * FW];
end;

initialization
  InitTables;

end.
