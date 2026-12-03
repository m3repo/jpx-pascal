unit Jpx.Transform;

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

  Inverse discrete wavelet transform (ISO/IEC 15444-1 Annex F) and inverse
  component transforms (Annex G).

  One level: the four sub-bands are interleaved into the resolution image
  (F.3.3, low-pass samples at even, high-pass at odd absolute coordinates -
  the parity of the tile-component origin counts, which pdf.js ignores),
  then every row and every column is filtered (1D_SR, F.3.6) with periodic
  symmetric extension (F.3.7). 5/3 in integers (F.3.8.1), 9/7 in Single
  (F.3.8.2).

  The extension is never stored: the lifting steps keep a symmetric signal
  symmetric, so a sample outside the signal always equals its mirror image
  inside, and the neighbour of the first or last sample is simply read from
  there. Columns are filtered a whole row at a time (each lifting step runs
  over complete rows), which touches memory in order. The arithmetic per
  sample is the same as in the textbook form, value for value. }

{$I jpx.inc}
{$POINTERMATH ON}

interface

{ One level of the reversible 5/3 transform, in place. aBuf holds the
  resolution in its top left corner with row stride aStride; on entry its
  four sub-bands lie in quadrants: LL (the next lower resolution) top left,
  HL right of it, LH below, HH bottom right, each in its natural size
    LL: ceil(u1/2)-ceil(u0/2)  x ceil(v1/2)-ceil(v0/2)
    HL: floor(u1/2)-floor(u0/2) x ceil(v1/2)-ceil(v0/2)
    LH: ceil(u1/2)-ceil(u0/2)  x floor(v1/2)-floor(v0/2)
    HH: floor(u1/2)-floor(u0/2) x floor(v1/2)-floor(v0/2)
  aU0..aU1, aV0..aV1 = extent of the resulting resolution on its own grid.
  On exit the resolution is there, sample by sample. }
procedure JpxIdwt53Level(aBuf: PInteger; aStride, aU0, aV0, aU1, aV1: Integer);

{ The same for the irreversible 9/7 transform. }
procedure JpxIdwt97Level(aBuf: PSingle; aStride, aU0, aV0, aU1, aV1: Integer);

{ The two halves of a level, for several threads: first the rows aY0..aY1-1
  (all rows of the level before any column), then the columns aX0..aX1-1.
  aW, aH = size of the resolution; aU0, aV0 = its origin. Rows and columns
  are independent of each other within their half. aTemp: scratch space of
  at least JpxIdwtTempSize(aW, aH) samples, owned by the caller (one per
  thread, reused - allocating it per call is slow with several threads). }
procedure JpxIdwt53Rows(aBuf: PInteger; aStride, aU0, aW, aY0, aY1: Integer; aTemp: PInteger);
procedure JpxIdwt53Cols(aBuf: PInteger; aStride, aV0, aH, aX0, aX1: Integer; aTemp: PInteger);
procedure JpxIdwt97Rows(aBuf: PSingle; aStride, aU0, aW, aY0, aY1: Integer; aTemp: PSingle);
procedure JpxIdwt97Cols(aBuf: PSingle; aStride, aV0, aH, aX0, aX1: Integer; aTemp: PSingle);
function JpxIdwtTempSize(aW, aH: Integer): Integer;

{ Inverse reversible component transform (G-6) on three planes of equal size. }
procedure JpxInverseRct(aY0, aY1, aY2: PInteger; aCount: Integer);

{ Inverse irreversible component transform (G-7). }
procedure JpxInverseIct(aY0, aY1, aY2: PSingle; aCount: Integer);

{ floor(a / 2^n) and ceil(a / 2^n) for any sign (n >= 0). }
function JpxFloorDivPow2(aA: Int64; aN: Integer): Int64;
function JpxCeilDivPow2(aA: Int64; aN: Integer): Int64;
function JpxCeilDiv(aA, aB: Int64): Int64;

implementation

const
  Alpha = -1.586134342059924;
  Beta = -0.052980118572961;
  Gamma = 0.882911075530934;
  Delta = 0.443506852043971;
  K = 1.230174104914001;

function JpxFloorDivPow2(aA: Int64; aN: Integer): Int64;
var
  D: Int64;
begin
  if aN >= 62 then
  begin
    if aA < 0 then
      Exit(-1)
    else
      Exit(0);
  end;
  D := Int64(1) shl aN;
  if aA >= 0 then
    Result := aA div D
  else
    Result := -((-aA + D - 1) div D);
end;

function JpxCeilDivPow2(aA: Int64; aN: Integer): Int64;
var
  D: Int64;
begin
  if aN >= 62 then
  begin
    if aA > 0 then
      Exit(1)
    else
      Exit(0);
  end;
  D := Int64(1) shl aN;
  if aA >= 0 then
    Result := (aA + D - 1) div D
  else
    Result := -((-aA) div D);
end;

function JpxCeilDiv(aA, aB: Int64): Int64;
begin
  if aA >= 0 then
    Result := (aA + aB - 1) div aB
  else
    Result := -((-aA) div aB);
end;

// floor(a / 4) and floor(a / 2) without a branch: subtracting the low bits
// leaves an exact multiple, which div divides without rounding
function FloorDiv4(aA: Integer): Integer; inline;
begin
  Result := (aA - (aA and 3)) div 4;
end;

function FloorDiv2(aA: Integer): Integer; inline;
begin
  Result := (aA - (aA and 1)) div 2;
end;

{ 1D_SR in place on aN samples aX[0..aN-1] (F.3.6); aI0 = absolute index of
  the first sample. The neighbours outside are their mirror images:
  aX[-1] = aX[1], aX[aN] = aX[aN - 2]. }
procedure Sr53(aX: PInteger; aN, aI0: Integer);
var
  J, Last: Integer;
begin
  if aN = 1 then
  begin
    if Odd(aI0) then
      aX[0] := FloorDiv2(aX[0]);
    Exit;
  end;
  // even (low-pass) samples: Y(2n) = X(2n) - floor((X(2n-1) + X(2n+1) + 2) / 4);
  // the first and the last sample have a mirrored neighbour
  Last := aN - 1;
  J := Ord(Odd(aI0));
  if J = 0 then
  begin
    aX[0] := aX[0] - FloorDiv4(aX[1] + aX[1] + 2);
    J := 2;
  end;
  while J < Last do
  begin
    aX[J] := aX[J] - FloorDiv4(aX[J - 1] + aX[J + 1] + 2);
    Inc(J, 2);
  end;
  if J = Last then
    aX[J] := aX[J] - FloorDiv4(aX[J - 1] + aX[J - 1] + 2);
  // odd (high-pass) samples: Y(2n+1) = X(2n+1) + floor((Y(2n) + Y(2n+2)) / 2)
  J := 1 - Ord(Odd(aI0));
  if J = 0 then
  begin
    aX[0] := aX[0] + FloorDiv2(aX[1] + aX[1]);
    J := 2;
  end;
  while J < Last do
  begin
    aX[J] := aX[J] + FloorDiv2(aX[J - 1] + aX[J + 1]);
    Inc(J, 2);
  end;
  if J = Last then
    aX[J] := aX[J] + FloorDiv2(aX[J - 1] + aX[J - 1]);
end;

{ The same for aW columns of aN rows (row stride aStride) at once: row J is
  filtered against the rows J - 1 and J + 1 as a whole. }
procedure Sr53Rows(aX: PInteger; aW, aStride, aN, aI0: Integer);
var
  J, X: Integer;
  Row, Up, Dn: PInteger;
begin
  if aN = 1 then
  begin
    if Odd(aI0) then
      for X := 0 to aW - 1 do
        aX[X] := FloorDiv2(aX[X]);
    Exit;
  end;
  J := Ord(Odd(aI0));
  while J < aN do
  begin
    Row := aX + J * aStride;
    if J > 0 then Up := Row - aStride else Up := aX + aStride;
    if J < aN - 1 then Dn := Row + aStride else Dn := aX + (aN - 2) * aStride;
    for X := 0 to aW - 1 do
      Row[X] := Row[X] - FloorDiv4(Up[X] + Dn[X] + 2);
    Inc(J, 2);
  end;
  J := 1 - Ord(Odd(aI0));
  while J < aN do
  begin
    Row := aX + J * aStride;
    if J > 0 then Up := Row - aStride else Up := aX + aStride;
    if J < aN - 1 then Dn := Row + aStride else Dn := aX + (aN - 2) * aStride;
    for X := 0 to aW - 1 do
      Row[X] := Row[X] + FloorDiv2(Up[X] + Dn[X]);
    Inc(J, 2);
  end;
end;

{ Steps 3 to 6 of 1D_SR (F.3.8.2). }
procedure Sr97(aX: PSingle; aN, aI0: Integer);

  procedure Lift(aFirst: Integer; aCoef: Single);
  var
    J, Last: Integer;
  begin
    // the first and the last sample have a mirrored neighbour
    J := aFirst;
    if J = 0 then
    begin
      aX[0] := aX[0] - aCoef * (aX[1] + aX[1]);
      J := 2;
    end;
    Last := aN - 1;
    while J < Last do
    begin
      aX[J] := aX[J] - aCoef * (aX[J - 1] + aX[J + 1]);
      Inc(J, 2);
    end;
    if J = Last then
      aX[J] := aX[J] - aCoef * (aX[J - 1] + aX[J - 1]);
  end;

var
  E: Integer;
begin
  // steps 3 to 6; steps 1 and 2 (even samples times K, odd ones times 1/K)
  // were done while interleaving. aN >= 2.
  E := Ord(Odd(aI0));   // index of the first even sample
  Lift(E, Delta);
  Lift(1 - E, Gamma);
  Lift(E, Beta);
  Lift(1 - E, Alpha);
end;

procedure Sr97Rows(aX: PSingle; aW, aStride, aN, aI0: Integer);

  procedure Lift(aFirst: Integer; aCoef: Single);
  var
    J, X: Integer;
    Row, Up, Dn: PSingle;
  begin
    J := aFirst;
    while J < aN do
    begin
      Row := aX + J * aStride;
      if J > 0 then Up := Row - aStride else Up := aX + aStride;
      if J < aN - 1 then Dn := Row + aStride else Dn := aX + (aN - 2) * aStride;
      for X := 0 to aW - 1 do
        Row[X] := Row[X] - aCoef * (Up[X] + Dn[X]);
      Inc(J, 2);
    end;
  end;

var
  E: Integer;
begin
  // as Sr97: scaled already, aN >= 2
  E := Ord(Odd(aI0));
  Lift(E, Delta);
  Lift(1 - E, Gamma);
  Lift(E, Beta);
  Lift(1 - E, Alpha);
end;

const
  // columns filtered together: Strip x height samples are gathered at a time
  Strip = 32;

{ Rows (HOR_SR) of one level in place: each row of the resolution holds its
  low-pass samples left and its high-pass samples right; they are
  interleaved (F.3.3) into aTemp, filtered and written back. }
procedure HorLevel53(aBuf: PInteger; aStride, aW, aH, aU0: Integer; aTemp: PInteger);
var
  Y, M, E, LW: Integer;
  Row: PInteger;
begin
  E := aU0 and 1;   // first sample is low-pass when the origin is even
  LW := (aW + 1 - E) div 2;
  for Y := 0 to aH - 1 do
  begin
    Row := aBuf + Y * aStride;
    for M := 0 to LW - 1 do
      aTemp[E + 2 * M] := Row[M];
    for M := 0 to aW - LW - 1 do
      aTemp[1 - E + 2 * M] := Row[LW + M];
    Sr53(aTemp, aW, aU0);
    Move(aTemp^, Row^, aW * SizeOf(Integer));
  end;
end;

{ Columns (VER_SR) of one level in place, Strip columns at a time: the low
  rows (top) and high rows (bottom) are interleaved into aTemp, filtered as
  rows and written back in their natural order. }
procedure VerLevel53(aBuf: PInteger; aStride, aW, aH, aV0: Integer; aTemp: PInteger);
var
  X0, N, K, E, LH, Src: Integer;
begin
  E := aV0 and 1;
  LH := (aH + 1 - E) div 2;
  X0 := 0;
  while X0 < aW do
  begin
    N := aW - X0;
    if N > Strip then
      N := Strip;
    for K := 0 to aH - 1 do
    begin
      if (K and 1) = E then
        Src := (K - E) div 2
      else
        Src := LH + (K - 1 + E) div 2;
      Move(aBuf[Src * aStride + X0], aTemp[K * Strip], N * SizeOf(Integer));
    end;
    Sr53Rows(aTemp, N, Strip, aH, aV0);
    for K := 0 to aH - 1 do
      Move(aTemp[K * Strip], aBuf[K * aStride + X0], N * SizeOf(Integer));
    Inc(X0, Strip);
  end;
end;

{ As HorLevel53; steps 1 and 2 of 1D_SR (low-pass samples times K,
  high-pass ones times 1/K) happen while interleaving. A single sample is
  not scaled (F.3.6: only halved when its index is odd). }
procedure HorLevel97(aBuf: PSingle; aStride, aW, aH, aU0: Integer; aTemp: PSingle);
var
  Y, M, E, LW: Integer;
  Row: PSingle;
begin
  if aW = 1 then
  begin
    if Odd(aU0) then
      for Y := 0 to aH - 1 do
        aBuf[Y * aStride] := aBuf[Y * aStride] * 0.5;
    Exit;
  end;
  E := aU0 and 1;
  LW := (aW + 1 - E) div 2;
  for Y := 0 to aH - 1 do
  begin
    Row := aBuf + Y * aStride;
    for M := 0 to LW - 1 do
      aTemp[E + 2 * M] := Row[M] * K;
    for M := 0 to aW - LW - 1 do
      aTemp[1 - E + 2 * M] := Row[LW + M] * (1 / K);
    Sr97(aTemp, aW, aU0);
    Move(aTemp^, Row^, aW * SizeOf(Single));
  end;
end;

procedure VerLevel97(aBuf: PSingle; aStride, aW, aH, aV0: Integer; aTemp: PSingle);
var
  X0, N, I, J, E, LH: Integer;
  Src, Dst: PSingle;
begin
  if aH = 1 then
  begin
    if Odd(aV0) then
      for I := 0 to aW - 1 do
        aBuf[I] := aBuf[I] * 0.5;
    Exit;
  end;
  E := aV0 and 1;
  LH := (aH + 1 - E) div 2;
  X0 := 0;
  while X0 < aW do
  begin
    N := aW - X0;
    if N > Strip then
      N := Strip;
    // gather with steps 1 and 2 (low rows times K, high rows times 1/K)
    for I := 0 to aH - 1 do
    begin
      Dst := aTemp + I * Strip;
      if (I and 1) = E then
      begin
        Src := aBuf + ((I - E) div 2) * aStride + X0;
        for J := 0 to N - 1 do
          Dst[J] := Src[J] * K;
      end
      else
      begin
        Src := aBuf + (LH + (I - 1 + E) div 2) * aStride + X0;
        for J := 0 to N - 1 do
          Dst[J] := Src[J] * (1 / K);
      end;
    end;
    Sr97Rows(aTemp, N, Strip, aH, aV0);
    for I := 0 to aH - 1 do
      Move(aTemp[I * Strip], aBuf[I * aStride + X0], N * SizeOf(Single));
    Inc(X0, Strip);
  end;
end;

function JpxIdwtTempSize(aW, aH: Integer): Integer;
begin
  Result := aH * Strip;
  if Result < aW then
    Result := aW;
end;

procedure JpxIdwt53Rows(aBuf: PInteger; aStride, aU0, aW, aY0, aY1: Integer; aTemp: PInteger);
begin
  if (aW > 0) and (aY1 > aY0) then
    HorLevel53(aBuf + aY0 * aStride, aStride, aW, aY1 - aY0, aU0, aTemp);
end;

procedure JpxIdwt53Cols(aBuf: PInteger; aStride, aV0, aH, aX0, aX1: Integer; aTemp: PInteger);
begin
  if (aH > 0) and (aX1 > aX0) then
    VerLevel53(aBuf + aX0, aStride, aX1 - aX0, aH, aV0, aTemp);
end;

procedure JpxIdwt97Rows(aBuf: PSingle; aStride, aU0, aW, aY0, aY1: Integer; aTemp: PSingle);
begin
  if (aW > 0) and (aY1 > aY0) then
    HorLevel97(aBuf + aY0 * aStride, aStride, aW, aY1 - aY0, aU0, aTemp);
end;

procedure JpxIdwt97Cols(aBuf: PSingle; aStride, aV0, aH, aX0, aX1: Integer; aTemp: PSingle);
begin
  if (aH > 0) and (aX1 > aX0) then
    VerLevel97(aBuf + aX0, aStride, aX1 - aX0, aH, aV0, aTemp);
end;

procedure JpxIdwt53Level(aBuf: PInteger; aStride, aU0, aV0, aU1, aV1: Integer);
var
  Temp: TArray<Integer>;
begin
  if (aU1 <= aU0) or (aV1 <= aV0) then
    Exit;
  SetLength(Temp, JpxIdwtTempSize(aU1 - aU0, aV1 - aV0));
  JpxIdwt53Rows(aBuf, aStride, aU0, aU1 - aU0, 0, aV1 - aV0, @Temp[0]);
  JpxIdwt53Cols(aBuf, aStride, aV0, aV1 - aV0, 0, aU1 - aU0, @Temp[0]);
end;

procedure JpxIdwt97Level(aBuf: PSingle; aStride, aU0, aV0, aU1, aV1: Integer);
var
  Temp: TArray<Single>;
begin
  if (aU1 <= aU0) or (aV1 <= aV0) then
    Exit;
  SetLength(Temp, JpxIdwtTempSize(aU1 - aU0, aV1 - aV0));
  JpxIdwt97Rows(aBuf, aStride, aU0, aU1 - aU0, 0, aV1 - aV0, @Temp[0]);
  JpxIdwt97Cols(aBuf, aStride, aV0, aV1 - aV0, 0, aU1 - aU0, @Temp[0]);
end;

procedure JpxInverseRct(aY0, aY1, aY2: PInteger; aCount: Integer);
var
  I, G: Integer;
begin
  for I := 0 to aCount - 1 do
  begin
    G := aY0[I] - FloorDiv4(aY1[I] + aY2[I]);
    aY0[I] := aY2[I] + G;   // R
    aY2[I] := aY1[I] + G;   // B
    aY1[I] := G;            // G
  end;
end;

procedure JpxInverseIct(aY0, aY1, aY2: PSingle; aCount: Integer);
var
  I: Integer;
  Y, Cb, Cr: Single;
begin
  for I := 0 to aCount - 1 do
  begin
    Y := aY0[I];
    Cb := aY1[I];
    Cr := aY2[I];
    aY0[I] := Y + 1.402 * Cr;
    aY1[I] := Y - 0.34413 * Cb - 0.71414 * Cr;
    aY2[I] := Y + 1.772 * Cb;
  end;
end;

end.
