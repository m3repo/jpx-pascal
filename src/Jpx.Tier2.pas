unit Jpx.Tier2;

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

  Tier 2 (ISO/IEC 15444-1 Annex B): the geometry of a tile - tile-components,
  resolution levels, sub-bands, precincts and code-blocks (B.2 to B.7) - and
  the packets (B.9 to B.12): tag trees, packet headers with bit stuffing,
  the five progression orders and progression order changes (POC), packet
  headers moved to PPM/PPT, SOP/EPH markers. Code-block contributions are
  collected per codeword segment, so that the bypass and termination modes
  of tier 1 work (pdf.js supports neither).

  The progression orders with a position loop (RPCL, PCRL, CPRL) follow
  B.12.1.3 to B.12.1.5 literally, on the reference grid. }

{$I jpx.inc}

interface

uses
  {$IFDEF FPC}SysUtils, Math{$ELSE}System.SysUtils, System.Math{$ENDIF}, Jpx.Types,
  Jpx.Codestream, Jpx.Tier1;

const
  CJpxMaxCodeBlocks = 8 * 1024 * 1024;   // per tile
  CJpxMaxPrecincts = 8 * 1024 * 1024;    // per tile
  CJpxMaxPackets = 32 * 1024 * 1024;     // per tile

type
  { Bit reader of packet headers (B.10.1): after a 0xFF byte only 7 bits. }
  TJpxBitReader = record
    Data: TBytes;
    Pos, Stop: Integer;
    Buf: Cardinal;
    Cnt: Integer;
    LastFF: Boolean;
    procedure Init(const aData: TBytes; aPos, aStop: Integer);
    function Bit: Integer;
    function Bits(aCount: Integer): Integer;
    { End of a packet header: rest of the byte, and the byte after 0xFF. }
    procedure Align;
  end;

  TJpxTagTree = record
  private
    FLevels: Integer;
    FW, FH, FOff: array[0..31] of Integer;
    FValue, FLow: TArray<Integer>;
  public
    procedure Init(aW, aH: Integer);
    { True when the value of leaf (aX, aY) is below aThreshold (B.10.2). }
    function Decode(var aBits: TJpxBitReader; aX, aY, aThreshold: Integer): Boolean;
  end;

  TJpxCodeBlock = record
    X0, Y0, X1, Y1: Integer;   // in sub-band coordinates
    Included: Boolean;         // in at least one packet so far
    ZeroBp: Integer;           // missing most significant bit-planes
    Lblock: Integer;
    Data: TBytes;              // codeword segments, one after the other
    DataLen: Integer;
    Segs: TArray<TJpxSegment>;
    SegCount: Integer;
  end;

  TJpxPrecBand = record        // one precinct within one sub-band
    CbX0, CbY0, CbW, CbH: Integer;   // its code-blocks (sub-band grid)
    Incl, Zbp: TJpxTagTree;
  end;

  TJpxBand = record
    Orient: Integer;           // JpxBandLL .. JpxBandHH
    X0, Y0, X1, Y1: Integer;   // sub-band extent (B-15)
    CbExpX, CbExpY: Integer;   // code-block size 2^Exp in this resolution
    GridX0, GridY0, GridW, GridH: Integer;
    Blocks: TArray<TJpxCodeBlock>;   // GridW x GridH
    Precs: TArray<TJpxPrecBand>;     // by precinct number
    function Width: Integer;
    function Height: Integer;
  end;

  TJpxResolution = record
    X0, Y0, X1, Y1: Integer;
    PPx, PPy: Integer;
    PrecX0, PrecY0, PrecW, PrecH: Integer;
    BandCount: Integer;
    Bands: array[0..2] of TJpxBand;
    LayersDone: TArray<Integer>;     // per precinct
    Skip: Boolean;                   // not needed (reduced resolution)
  end;

  TJpxTileComp = record
    X0, Y0, X1, Y1: Integer;   // tile-component on the component grid (B-12)
    Dx, Dy: Integer;
    Style: TJpxCodingStyle;
    Quant: TJpxQuant;
    Roi: Integer;
    Res: TArray<TJpxResolution>;
  end;

  TJpxPacket = record
    C, R, P, L: Integer;
  end;

  TJpxTile = class
  private
    FCs: TJpxCodestream;
    FBody: TBytes;                   // packet data of all tile-parts
    FPartStart: TArray<Integer>;     // where each tile-part begins in FBody
    FHeaders: TBytes;                // PPM/PPT packet headers, '' = inline
    FSeparateHeaders: Boolean;
    FPacketLimit: Integer;           // see PacketList
    FPacketsFull: Boolean;
    procedure BuildComp(aComp: Integer);
    procedure AddPacket(var aList: TArray<TJpxPacket>; var aCount: Integer;
      aC, aR, aP, aL: Integer);
    procedure AddPacketsLRCP(const aPoc: TJpxPoc; var aList: TArray<TJpxPacket>; var aCount: Integer);
    procedure AddPacketsPositional(const aPoc: TJpxPoc; var aList: TArray<TJpxPacket>;
      var aCount: Integer);
    function PacketList: TArray<TJpxPacket>;
    procedure CollectData;
  public
    Index: Integer;
    X0, Y0, X1, Y1: Integer;   // on the reference grid
    Cod: TJpxCod;
    Comps: TArray<TJpxTileComp>;
    Truncated: Boolean;        // packet data ended early or were damaged
    PacketsRead, PacketsTotal: Integer;
    Messages: TJpxMessages;
    constructor Create(aCs: TJpxCodestream; aIndex: Integer);
    { Geometry; aMaxRes[c] = highest resolution needed of component c (the
      others are parsed but their data are not kept). }
    procedure Build(const aMaxRes: TArray<Integer>);
    { Reads all packets of the tile. aStruct/aPartNodes: when given, every
      packet is added as a structure node under its tile-part. }
    procedure ReadPackets(aCancel: TJpxCancelEvent; aStruct: TJpxStructBuilder;
      const aPartNodes: TArray<Integer>);
  end;

implementation

resourcestring
  SErrHeaderEnd = 'packet header extends beyond the data';
  SErrTagTree = 'tag tree value out of range';
  SErrLblock = 'code-block length indicator too large';
  SErrTooMany = 'tile %d: too many %s (%d)';
  SMsgTooManyPackets = 'tile %d: data end after %d packets; the headers ask for more ' +
    'packets than there are bytes';
  SErrPasses = 'code-block with more than 164 coding passes';
  SMsgTruncated = 'tile %d: data end after %d of %d packets';
  SMsgBodyShort = 'tile %d: code-block data extend beyond the tile-part';
  STxtPacket = 'A packet: header (which code-blocks contribute, how many passes, how many bytes), then their data.';

{ ---- TJpxBitReader ---------------------------------------------------------- }

procedure TJpxBitReader.Init(const aData: TBytes; aPos, aStop: Integer);
begin
  Data := aData;
  Pos := aPos;
  if aStop > Length(aData) then
    aStop := Length(aData);
  Stop := aStop;
  Buf := 0;
  Cnt := 0;
  LastFF := False;
end;

function TJpxBitReader.Bit: Integer;
var
  B: Byte;
begin
  if Cnt = 0 then
  begin
    if Pos >= Stop then
      raise EJpxError.CreateAt(Pos, SErrHeaderEnd);
    B := Data[Pos];
    Inc(Pos);
    Buf := B;
    if LastFF then
      Cnt := 7
    else
      Cnt := 8;
    LastFF := B = $FF;
  end;
  Dec(Cnt);
  Result := (Buf shr Cnt) and 1;
end;

function TJpxBitReader.Bits(aCount: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to aCount do
    Result := (Result shl 1) or Bit;
end;

procedure TJpxBitReader.Align;
begin
  Cnt := 0;
  if LastFF then
  begin
    LastFF := False;
    if Pos < Stop then
      Inc(Pos);
  end;
end;

{ ---- TJpxTagTree ------------------------------------------------------------ }

procedure TJpxTagTree.Init(aW, aH: Integer);
var
  N, I: Integer;
begin
  FLevels := 0;
  N := 0;
  repeat
    FW[FLevels] := aW;
    FH[FLevels] := aH;
    FOff[FLevels] := N;
    Inc(N, aW * aH);
    Inc(FLevels);
    if (aW <= 1) and (aH <= 1) then
      Break;
    aW := (aW + 1) div 2;
    aH := (aH + 1) div 2;
  until FLevels > High(FW);
  SetLength(FValue, N);
  SetLength(FLow, N);
  for I := 0 to N - 1 do
  begin
    FValue[I] := MaxInt;
    FLow[I] := 0;
  end;
end;

function TJpxTagTree.Decode(var aBits: TJpxBitReader; aX, aY, aThreshold: Integer): Boolean;
var
  Path: array[0..31] of Integer;
  Lev, Node, Low: Integer;
begin
  for Lev := 0 to FLevels - 1 do
    Path[Lev] := FOff[Lev] + (aY shr Lev) * FW[Lev] + (aX shr Lev);
  Low := 0;
  for Lev := FLevels - 1 downto 0 do
  begin
    Node := Path[Lev];
    if Low > FLow[Node] then
      FLow[Node] := Low
    else
      Low := FLow[Node];
    while (Low < aThreshold) and (Low < FValue[Node]) do
      if aBits.Bit <> 0 then
        FValue[Node] := Low
      else
        Inc(Low);
    FLow[Node] := Low;
  end;
  Result := FValue[Path[0]] < aThreshold;
end;

{ ---- TJpxBand --------------------------------------------------------------- }

function TJpxBand.Width: Integer;
begin
  Result := X1 - X0;
end;

function TJpxBand.Height: Integer;
begin
  Result := Y1 - Y0;
end;

{ ---- TJpxTile ---------------------------------------------------------------- }

function CeilDivI(aA, aB: Int64): Integer;
begin
  if aA >= 0 then
    Result := Integer((aA + aB - 1) div aB)
  else
    Result := Integer(-((-aA) div aB));
end;

function FloorDivP(aA: Int64; aN: Integer): Integer;
begin
  if aN > 40 then
    aN := 40;
  if aA >= 0 then
    Result := Integer(aA shr aN)
  else
    Result := Integer(-((-aA + (Int64(1) shl aN) - 1) shr aN));
end;

function CeilDivP(aA: Int64; aN: Integer): Integer;
begin
  if aN > 40 then
    aN := 40;
  if aA >= 0 then
    Result := Integer((aA + (Int64(1) shl aN) - 1) shr aN)
  else
    Result := Integer(-((-aA) shr aN));
end;

function FloorLog2(aValue: Integer): Integer;
begin
  Result := 0;
  while aValue > 1 do
  begin
    aValue := aValue shr 1;
    Inc(Result);
  end;
end;

constructor TJpxTile.Create(aCs: TJpxCodestream; aIndex: Integer);
var
  P, Q: Integer;
  Siz: TJpxSiz;
begin
  inherited Create;
  FCs := aCs;
  Index := aIndex;
  Siz := aCs.Siz;
  // B.3, tile on the reference grid
  P := aIndex mod Integer(Siz.TilesX);
  Q := aIndex div Integer(Siz.TilesX);
  X0 := Integer(Max(Int64(Siz.XTOsiz) + Int64(P) * Siz.XTsiz, Int64(Siz.XOsiz)));
  Y0 := Integer(Max(Int64(Siz.YTOsiz) + Int64(Q) * Siz.YTsiz, Int64(Siz.YOsiz)));
  X1 := Integer(Min(Int64(Siz.XTOsiz) + Int64(P + 1) * Siz.XTsiz, Int64(Siz.Xsiz)));
  Y1 := Integer(Min(Int64(Siz.YTOsiz) + Int64(Q + 1) * Siz.YTsiz, Int64(Siz.Ysiz)));
  Cod := aCs.TileCod(aIndex);
end;

procedure TJpxTile.BuildComp(aComp: Integer);
var
  TC: ^TJpxTileComp;
  R, NL, Nb, B, I, J, K, Xob, Yob, PPxB, PPyB: Integer;
  Res: ^TJpxResolution;
  Band: ^TJpxBand;
  Prec: ^TJpxPrecBand;
  Blk: ^TJpxCodeBlock;
  Bx0, By0, Bx1, By1, Px, Py: Int64;
begin
  TC := @Comps[aComp];
  NL := TC.Style.Levels;
  SetLength(TC.Res, NL + 1);
  for R := 0 to NL do
  begin
    Res := @TC.Res[R];
    // B.5, resolution on its grid
    Res.X0 := CeilDivP(TC.X0, NL - R);
    Res.Y0 := CeilDivP(TC.Y0, NL - R);
    Res.X1 := CeilDivP(TC.X1, NL - R);
    Res.Y1 := CeilDivP(TC.Y1, NL - R);
    Res.PPx := TC.Style.PPx[R];
    Res.PPy := TC.Style.PPy[R];
    // B.6, precincts
    if Res.X1 > Res.X0 then
    begin
      Res.PrecX0 := FloorDivP(Res.X0, Res.PPx);
      Res.PrecW := CeilDivP(Res.X1, Res.PPx) - Res.PrecX0;
    end;
    if Res.Y1 > Res.Y0 then
    begin
      Res.PrecY0 := FloorDivP(Res.Y0, Res.PPy);
      Res.PrecH := CeilDivP(Res.Y1, Res.PPy) - Res.PrecY0;
    end;
    if Int64(Res.PrecW) * Res.PrecH > CJpxMaxPrecincts then
      raise EJpxError.CreateAt(-1, Format(SErrTooMany, [Index, 'precincts',
        Int64(Res.PrecW) * Res.PrecH]));
    SetLength(Res.LayersDone, Res.PrecW * Res.PrecH);
    if R = 0 then
    begin
      Res.BandCount := 1;
      PPxB := Res.PPx;
      PPyB := Res.PPy;
    end
    else
    begin
      Res.BandCount := 3;
      PPxB := Res.PPx - 1;
      PPyB := Res.PPy - 1;
    end;
    for B := 0 to Res.BandCount - 1 do
    begin
      Band := @Res.Bands[B];
      if R = 0 then
      begin
        Band.Orient := JpxBandLL;
        Nb := NL;
        Xob := 0;
        Yob := 0;
      end
      else
      begin
        Band.Orient := B + 1;
        Nb := NL - R + 1;
        Xob := Ord(Band.Orient in [JpxBandHL, JpxBandHH]);
        Yob := Ord(Band.Orient in [JpxBandLH, JpxBandHH]);
      end;
      // B-15
      if Nb = 0 then
      begin
        Band.X0 := TC.X0;
        Band.Y0 := TC.Y0;
        Band.X1 := TC.X1;
        Band.Y1 := TC.Y1;
      end
      else
      begin
        Band.X0 := CeilDivP(Int64(TC.X0) - (Int64(Xob) shl (Nb - 1)), Nb);
        Band.Y0 := CeilDivP(Int64(TC.Y0) - (Int64(Yob) shl (Nb - 1)), Nb);
        Band.X1 := CeilDivP(Int64(TC.X1) - (Int64(Xob) shl (Nb - 1)), Nb);
        Band.Y1 := CeilDivP(Int64(TC.Y1) - (Int64(Yob) shl (Nb - 1)), Nb);
      end;
      // B.7, code-block size within this resolution
      Band.CbExpX := TC.Style.XcbExp;
      if Band.CbExpX > PPxB then
        Band.CbExpX := PPxB;
      Band.CbExpY := TC.Style.YcbExp;
      if Band.CbExpY > PPyB then
        Band.CbExpY := PPyB;
      if (Band.X1 > Band.X0) and (Band.Y1 > Band.Y0) then
      begin
        Band.GridX0 := FloorDivP(Band.X0, Band.CbExpX);
        Band.GridY0 := FloorDivP(Band.Y0, Band.CbExpY);
        Band.GridW := CeilDivP(Band.X1, Band.CbExpX) - Band.GridX0;
        Band.GridH := CeilDivP(Band.Y1, Band.CbExpY) - Band.GridY0;
      end;
      if Int64(Band.GridW) * Band.GridH > CJpxMaxCodeBlocks then
        raise EJpxError.CreateAt(-1, Format(SErrTooMany, [Index, 'code-blocks',
          Int64(Band.GridW) * Band.GridH]));
      SetLength(Band.Blocks, Band.GridW * Band.GridH);
      for J := 0 to Band.GridH - 1 do
        for I := 0 to Band.GridW - 1 do
        begin
          Blk := @Band.Blocks[J * Band.GridW + I];
          Blk.X0 := Integer(Max(Int64(Band.GridX0 + I) shl Band.CbExpX, Int64(Band.X0)));
          Blk.Y0 := Integer(Max(Int64(Band.GridY0 + J) shl Band.CbExpY, Int64(Band.Y0)));
          Blk.X1 := Integer(Min(Int64(Band.GridX0 + I + 1) shl Band.CbExpX, Int64(Band.X1)));
          Blk.Y1 := Integer(Min(Int64(Band.GridY0 + J + 1) shl Band.CbExpY, Int64(Band.Y1)));
          Blk.Lblock := 3;
        end;
      // precincts in this sub-band, their code-blocks and tag trees
      SetLength(Band.Precs, Res.PrecW * Res.PrecH);
      for K := 0 to Res.PrecW * Res.PrecH - 1 do
      begin
        Prec := @Band.Precs[K];
        Px := Res.PrecX0 + K mod Res.PrecW;
        Py := Res.PrecY0 + K div Res.PrecW;
        Bx0 := Max(Px shl PPxB, Int64(Band.X0));
        By0 := Max(Py shl PPyB, Int64(Band.Y0));
        Bx1 := Min((Px + 1) shl PPxB, Int64(Band.X1));
        By1 := Min((Py + 1) shl PPyB, Int64(Band.Y1));
        if (Bx1 > Bx0) and (By1 > By0) then
        begin
          Prec.CbX0 := FloorDivP(Bx0, Band.CbExpX);
          Prec.CbY0 := FloorDivP(By0, Band.CbExpY);
          Prec.CbW := CeilDivP(Bx1, Band.CbExpX) - Prec.CbX0;
          Prec.CbH := CeilDivP(By1, Band.CbExpY) - Prec.CbY0;
          Prec.Incl.Init(Prec.CbW, Prec.CbH);
          Prec.Zbp.Init(Prec.CbW, Prec.CbH);
        end;
      end;
    end;
  end;
end;

procedure TJpxTile.Build(const aMaxRes: TArray<Integer>);
var
  C, R: Integer;
  Info: TJpxComponentInfo;
begin
  SetLength(Comps, FCs.Siz.ComponentCount);
  for C := 0 to High(Comps) do
  begin
    Info := FCs.Siz.Components[C];
    Comps[C].Dx := Info.Dx;
    Comps[C].Dy := Info.Dy;
    // B-12
    Comps[C].X0 := CeilDivI(X0, Info.Dx);
    Comps[C].Y0 := CeilDivI(Y0, Info.Dy);
    Comps[C].X1 := CeilDivI(X1, Info.Dx);
    Comps[C].Y1 := CeilDivI(Y1, Info.Dy);
    Comps[C].Style := FCs.CodingStyle(Index, C);
    Comps[C].Quant := FCs.Quant(Index, C);
    Comps[C].Roi := FCs.RoiShift(Index, C);
    BuildComp(C);
    for R := 0 to High(Comps[C].Res) do
      Comps[C].Res[R].Skip := (C <= High(aMaxRes)) and (R > aMaxRes[C]);
  end;
end;

procedure TJpxTile.AddPacket(var aList: TArray<TJpxPacket>; var aCount: Integer;
  aC, aR, aP, aL: Integer);
begin
  if aCount >= FPacketLimit then
  begin
    FPacketsFull := True;
    Exit;
  end;
  if aCount >= CJpxMaxPackets then
    raise EJpxError.CreateAt(-1, Format(SErrTooMany, [-1, 'packets', aCount]));
  if aCount = Length(aList) then
    SetLength(aList, aCount * 2 + 256);
  aList[aCount].C := aC;
  aList[aCount].R := aR;
  aList[aCount].P := aP;
  aList[aCount].L := aL;
  Inc(aCount);
end;

{ LRCP and RLCP (B.12.1.1, B.12.1.2) }
procedure TJpxTile.AddPacketsLRCP(const aPoc: TJpxPoc; var aList: TArray<TJpxPacket>;
  var aCount: Integer);

  procedure Precincts(aC, aR, aL: Integer);
  var
    P: Integer;
    Res: ^TJpxResolution;
  begin
    if aR >= Length(Comps[aC].Res) then
      Exit;
    Res := @Comps[aC].Res[aR];
    for P := 0 to Res.PrecW * Res.PrecH - 1 do
      if aL >= Res.LayersDone[P] then
      begin
        AddPacket(aList, aCount, aC, aR, P, aL);
        if FPacketsFull then
          Exit;
        Res.LayersDone[P] := aL + 1;
      end;
  end;

var
  L, R, C: Integer;
begin
  if aPoc.Order = JpxLRCP then
  begin
    for L := 0 to aPoc.LayerEnd - 1 do
      for R := aPoc.ResStart to aPoc.ResEnd - 1 do
        for C := aPoc.CompStart to aPoc.CompEnd - 1 do
        begin
          Precincts(C, R, L);
          if FPacketsFull then
            Exit;
        end;
  end
  else
    for R := aPoc.ResStart to aPoc.ResEnd - 1 do
      for L := 0 to aPoc.LayerEnd - 1 do
        for C := aPoc.CompStart to aPoc.CompEnd - 1 do
        begin
          Precincts(C, R, L);
          if FPacketsFull then
            Exit;
        end;
end;

{ RPCL, PCRL, CPRL (B.12.1.3 to B.12.1.5): positions on the reference grid
  at which a precinct of some component and resolution begins. }
procedure TJpxTile.AddPacketsPositional(const aPoc: TJpxPoc; var aList: TArray<TJpxPacket>;
  var aCount: Integer);
var
  StepX, StepY: Int64;

  // precinct number of component aC, resolution aR at (aX, aY), -1 = none
  function PrecinctAt(aC, aR: Integer; aX, aY: Int64): Integer;
  var
    TC: ^TJpxTileComp;
    Res: ^TJpxResolution;
    Lev, Rpx, Rpy, Pi, Pj: Integer;
  begin
    Result := -1;
    TC := @Comps[aC];
    if aR >= Length(TC.Res) then
      Exit;
    Res := @TC.Res[aR];
    if (Res.PrecW = 0) or (Res.PrecH = 0) then
      Exit;
    Lev := Length(TC.Res) - 1 - aR;
    Rpx := Res.PPx + Lev;
    Rpy := Res.PPy + Lev;
    if Rpx > 40 then Rpx := 40;
    if Rpy > 40 then Rpy := 40;
    if not ((aY mod (Int64(TC.Dy) shl Rpy) = 0) or
       ((aY = Y0) and ((Int64(Res.Y0) shl Lev) mod (Int64(1) shl Rpy) <> 0))) then
      Exit;
    if not ((aX mod (Int64(TC.Dx) shl Rpx) = 0) or
       ((aX = X0) and ((Int64(Res.X0) shl Lev) mod (Int64(1) shl Rpx) <> 0))) then
      Exit;
    Pi := FloorDivP(CeilDivI(aX, Int64(TC.Dx) shl Lev), Res.PPx) - Res.PrecX0;
    Pj := FloorDivP(CeilDivI(aY, Int64(TC.Dy) shl Lev), Res.PPy) - Res.PrecY0;
    if (Pi < 0) or (Pi >= Res.PrecW) or (Pj < 0) or (Pj >= Res.PrecH) then
      Exit;
    Result := Pi + Pj * Res.PrecW;
  end;

  procedure Layers(aC, aR, aP: Integer);
  var
    L: Integer;
    Res: ^TJpxResolution;
  begin
    Res := @Comps[aC].Res[aR];
    for L := 0 to aPoc.LayerEnd - 1 do
      if L >= Res.LayersDone[aP] then
      begin
        AddPacket(aList, aCount, aC, aR, aP, L);
        if FPacketsFull then
          Exit;
        Res.LayersDone[aP] := L + 1;
      end;
  end;

  procedure Steps(aCompFrom, aCompTo: Integer);
  var
    C, R, Lev: Integer;
    S: Int64;
  begin
    StepX := Int64(1) shl 40;
    StepY := Int64(1) shl 40;
    for C := aCompFrom to aCompTo - 1 do
      for R := 0 to High(Comps[C].Res) do
      begin
        Lev := High(Comps[C].Res) - R;
        S := Int64(Comps[C].Dx) shl Min(Comps[C].Res[R].PPx + Lev, 40);
        if S < StepX then
          StepX := S;
        S := Int64(Comps[C].Dy) shl Min(Comps[C].Res[R].PPy + Lev, 40);
        if S < StepY then
          StepY := S;
      end;
  end;

var
  C, R, P: Integer;
  X, Y: Int64;
begin
  case aPoc.Order of
    JpxRPCL:
      begin
        Steps(aPoc.CompStart, aPoc.CompEnd);
        for R := aPoc.ResStart to aPoc.ResEnd - 1 do
        begin
          Y := Y0;
          while Y < Y1 do
          begin
            X := X0;
            while X < X1 do
            begin
              for C := aPoc.CompStart to aPoc.CompEnd - 1 do
              begin
                P := PrecinctAt(C, R, X, Y);
                if P >= 0 then
                  Layers(C, R, P);
                if FPacketsFull then
                  Exit;
              end;
              X := X + StepX - X mod StepX;
            end;
            Y := Y + StepY - Y mod StepY;
          end;
        end;
      end;
    JpxPCRL:
      begin
        Steps(aPoc.CompStart, aPoc.CompEnd);
        Y := Y0;
        while Y < Y1 do
        begin
          X := X0;
          while X < X1 do
          begin
            for C := aPoc.CompStart to aPoc.CompEnd - 1 do
              for R := aPoc.ResStart to aPoc.ResEnd - 1 do
              begin
                P := PrecinctAt(C, R, X, Y);
                if P >= 0 then
                  Layers(C, R, P);
                if FPacketsFull then
                  Exit;
              end;
            X := X + StepX - X mod StepX;
          end;
          Y := Y + StepY - Y mod StepY;
        end;
      end;
  else
    // CPRL
    for C := aPoc.CompStart to aPoc.CompEnd - 1 do
    begin
      Steps(C, C + 1);
      Y := Y0;
      while Y < Y1 do
      begin
        X := X0;
        while X < X1 do
        begin
          for R := aPoc.ResStart to aPoc.ResEnd - 1 do
          begin
            P := PrecinctAt(C, R, X, Y);
            if P >= 0 then
              Layers(C, R, P);
            if FPacketsFull then
              Exit;
          end;
          X := X + StepX - X mod StepX;
        end;
        Y := Y + StepY - Y mod StepY;
      end;
    end;
  end;
end;

function TJpxTile.PacketList: TArray<TJpxPacket>;
var
  Pocs: TArray<TJpxPoc>;
  I, C, R, MaxRes, Count: Integer;
  Poc: TJpxPoc;
begin
  Result := nil;
  Count := 0;
  MaxRes := 0;
  // Every packet header takes at least one byte (it ends byte-aligned,
  // B.10), so there cannot be more packets than header bytes. Damaged
  // headers may ask for millions of packets per tile; the list stops one
  // packet after the bytes run out, which is enough to report the end.
  if FSeparateHeaders then
    FPacketLimit := Length(FHeaders) + 1
  else
    FPacketLimit := Length(FBody) + 1;
  FPacketsFull := False;
  for C := 0 to High(Comps) do
    if Length(Comps[C].Res) > MaxRes then
      MaxRes := Length(Comps[C].Res);
  for C := 0 to High(Comps) do
    for R := 0 to High(Comps[C].Res) do
      if Length(Comps[C].Res[R].LayersDone) > 0 then
        FillChar(Comps[C].Res[R].LayersDone[0], Length(Comps[C].Res[R].LayersDone) * SizeOf(Integer), 0);
  Pocs := FCs.TilePoc(Index);
  if Length(Pocs) = 0 then
  begin
    SetLength(Pocs, 1);
    Pocs[0].ResStart := 0;
    Pocs[0].CompStart := 0;
    Pocs[0].LayerEnd := Cod.Layers;
    Pocs[0].ResEnd := MaxRes;
    Pocs[0].CompEnd := Length(Comps);
    Pocs[0].Order := Cod.Progression;
  end;
  for I := 0 to High(Pocs) do
  begin
    Poc := Pocs[I];
    if Poc.LayerEnd > Cod.Layers then
      Poc.LayerEnd := Cod.Layers;
    if Poc.ResEnd > MaxRes then
      Poc.ResEnd := MaxRes;
    if Poc.CompEnd > Length(Comps) then
      Poc.CompEnd := Length(Comps);
    if (Poc.ResStart >= Poc.ResEnd) or (Poc.CompStart >= Poc.CompEnd) or (Poc.LayerEnd <= 0) then
      Continue;
    if Poc.Order in [JpxLRCP, JpxRLCP] then
      AddPacketsLRCP(Poc, Result, Count)
    else
      AddPacketsPositional(Poc, Result, Count);
    if FPacketsFull then
      Break;
  end;
  SetLength(Result, Count);
end;

{ Packet data of the tile-parts, and the packet headers from PPM/PPT. }
procedure TJpxTile.CollectData;
var
  I, N, Total, PartIdx, HdrLen, HdrPos: Integer;
  Part: TJpxTilePart;
  Ppm: TBytes;
  P: Integer;
  Nppm: Cardinal;
  PartNo: TArray<Integer>;
  Src: TBytes;
begin
  Total := 0;
  for I := 0 to High(FCs.Tiles[Index].Parts) do
    Inc(Total, FCs.TileParts[FCs.Tiles[Index].Parts[I]].DataLength);
  SetLength(FBody, Total);
  SetLength(FPartStart, Length(FCs.Tiles[Index].Parts));
  Src := FCs.Data;
  N := 0;
  for I := 0 to High(FCs.Tiles[Index].Parts) do
  begin
    Part := FCs.TileParts[FCs.Tiles[Index].Parts[I]];
    FPartStart[I] := N;
    if Part.DataLength > 0 then
      Move(Src[Part.DataOffset], FBody[N], Part.DataLength);
    Inc(N, Part.DataLength);
  end;

  FSeparateHeaders := False;
  FHeaders := nil;
  if FCs.HasPpm then
  begin
    // Nppm-delimited chunks, one per tile-part in codestream order (A.7.4)
    FSeparateHeaders := True;
    Ppm := FCs.PpmData;
    SetLength(PartNo, Length(FCs.TileParts));
    P := 0;
    HdrLen := 0;
    for PartIdx := 0 to High(FCs.TileParts) do
    begin
      if P + 4 > Length(Ppm) then
        Break;
      Nppm := (Cardinal(Ppm[P]) shl 24) or (Cardinal(Ppm[P + 1]) shl 16) or
        (Cardinal(Ppm[P + 2]) shl 8) or Ppm[P + 3];
      Inc(P, 4);
      if Int64(P) + Nppm > Length(Ppm) then
        Nppm := Length(Ppm) - P;
      if FCs.TileParts[PartIdx].Tile = Index then
      begin
        HdrPos := Length(FHeaders);
        SetLength(FHeaders, HdrPos + Integer(Nppm));
        if Nppm > 0 then
          Move(Ppm[P], FHeaders[HdrPos], Nppm);
        Inc(HdrLen, Nppm);
      end;
      Inc(P, Nppm);
    end;
  end
  else if Length(FCs.Tiles[Index].PptData) > 0 then
  begin
    FSeparateHeaders := True;
    FHeaders := FCs.Tiles[Index].PptData;
  end;
end;

procedure TJpxTile.ReadPackets(aCancel: TJpxCancelEvent; aStruct: TJpxStructBuilder;
  const aPartNodes: TArray<Integer>);
type
  TContribution = record
    Band, Block, Seg, Passes, Len: Integer;
  end;
var
  Packets: TArray<TJpxPacket>;
  Contrib: TArray<TContribution>;
  NContrib: Integer;
  Hdr: TJpxBitReader;
  BodyPos, BodyEnd, I, K, B, Cx, Cy, N, Passes, SegNo, NewPasses, Bits, Len, Avail, Start: Integer;
  Pk: TJpxPacket;
  Res: ^TJpxResolution;
  Band: ^TJpxBand;
  Prec: ^TJpxPrecBand;
  Blk: ^TJpxCodeBlock;
  Seg: ^TJpxSegment;
  Style: Integer;
  Included, First, Cancel: Boolean;
  PacketStart, PartIdx, Node: Integer;

  procedure NewSeg(var aBlk: TJpxCodeBlock; aIndex: Integer);
  begin
    if aIndex >= Length(aBlk.Segs) then
      SetLength(aBlk.Segs, aIndex + 4);
    aBlk.Segs[aIndex] := Default(TJpxSegment);
    aBlk.Segs[aIndex].Start := -1;
    // B.10.7 / D.6: how many passes one codeword segment may carry
    if Style and JpxCbTermAll <> 0 then
      aBlk.Segs[aIndex].MaxPasses := 1
    else if Style and JpxCbBypass <> 0 then
    begin
      if aIndex = 0 then
        aBlk.Segs[aIndex].MaxPasses := 10
      else if aBlk.Segs[aIndex - 1].MaxPasses in [1, 10] then
        aBlk.Segs[aIndex].MaxPasses := 2
      else
        aBlk.Segs[aIndex].MaxPasses := 1;
    end
    else
      aBlk.Segs[aIndex].MaxPasses := 109;
    aBlk.SegCount := aIndex + 1;
  end;

  function ReadPasses: Integer;
  begin
    // Table B.4
    if Hdr.Bit = 0 then
      Exit(1);
    if Hdr.Bit = 0 then
      Exit(2);
    Result := Hdr.Bits(2);
    if Result < 3 then
      Exit(Result + 3);
    Result := Hdr.Bits(5);
    if Result < 31 then
      Exit(Result + 6);
    Result := Hdr.Bits(7) + 37;
  end;

  procedure AddContrib(aBand, aBlock, aSeg, aPasses, aLen: Integer);
  begin
    if NContrib = Length(Contrib) then
      SetLength(Contrib, NContrib * 2 + 64);
    Contrib[NContrib].Band := aBand;
    Contrib[NContrib].Block := aBlock;
    Contrib[NContrib].Seg := aSeg;
    Contrib[NContrib].Passes := aPasses;
    Contrib[NContrib].Len := aLen;
    Inc(NContrib);
  end;

  procedure Append(var aBlk: TJpxCodeBlock; aPos, aLen: Integer);
  var
    Cap: Integer;
  begin
    if aLen <= 0 then
      Exit;
    if aBlk.DataLen + aLen > Length(aBlk.Data) then
    begin
      Cap := Length(aBlk.Data) * 2;
      if Cap < aBlk.DataLen + aLen then
        Cap := aBlk.DataLen + aLen;
      SetLength(aBlk.Data, Cap);
    end;
    Move(FBody[aPos], aBlk.Data[aBlk.DataLen], aLen);
    Inc(aBlk.DataLen, aLen);
  end;

  function FileOffset(aBodyPos: Integer): Int64;
  var
    J: Integer;
  begin
    J := High(FPartStart);
    while (J > 0) and (FPartStart[J] > aBodyPos) do
      Dec(J);
    Result := FCs.TileParts[FCs.Tiles[Index].Parts[J]].DataOffset + (aBodyPos - FPartStart[J]);
    PartIdx := J;
  end;

begin
  CollectData;
  Packets := PacketList;
  PacketsTotal := Length(Packets);
  PacketsRead := 0;
  BodyPos := 0;
  BodyEnd := Length(FBody);
  if FSeparateHeaders then
    Hdr.Init(FHeaders, 0, Length(FHeaders));
  NContrib := 0;
  try
    for I := 0 to High(Packets) do
    begin
      if (I and 255 = 0) and Assigned(aCancel) then
      begin
        Cancel := False;
        aCancel(Cancel);
        if Cancel then
          Exit;
      end;
      if (BodyPos >= BodyEnd) and (not FSeparateHeaders or (Hdr.Pos >= Hdr.Stop)) then
        Break;
      Pk := Packets[I];
      Res := @Comps[Pk.C].Res[Pk.R];
      Style := Comps[Pk.C].Style.BlockStyle;
      PacketStart := BodyPos;
      // SOP (A.8.1) before the header, always in the tile data
      if Cod.Sop and (BodyPos + 1 < BodyEnd) and (FBody[BodyPos] = $FF) and
         (FBody[BodyPos + 1] = $91) then
        Inc(BodyPos, 6);
      if not FSeparateHeaders then
        Hdr.Init(FBody, BodyPos, BodyEnd);
      NContrib := 0;
      if Hdr.Bit <> 0 then
        for B := 0 to Res.BandCount - 1 do
        begin
          Band := @Res.Bands[B];
          Prec := @Band.Precs[Pk.P];
          for Cy := Prec.CbY0 to Prec.CbY0 + Prec.CbH - 1 do
            for Cx := Prec.CbX0 to Prec.CbX0 + Prec.CbW - 1 do
            begin
              K := (Cy - Band.GridY0) * Band.GridW + (Cx - Band.GridX0);
              Blk := @Band.Blocks[K];
              First := not Blk.Included;
              if First then
                Included := Prec.Incl.Decode(Hdr, Cx - Prec.CbX0, Cy - Prec.CbY0, Pk.L + 1)
              else
                Included := Hdr.Bit <> 0;
              if not Included then
                Continue;
              if First then
              begin
                N := 0;
                while not Prec.Zbp.Decode(Hdr, Cx - Prec.CbX0, Cy - Prec.CbY0, N + 1) do
                begin
                  Inc(N);
                  if N > 74 then
                    raise EJpxError.CreateAt(Hdr.Pos, SErrTagTree);
                end;
                Blk.ZeroBp := N;
                Blk.Included := True;
                NewSeg(Blk^, 0);
                SegNo := 0;
              end
              else
              begin
                SegNo := Blk.SegCount - 1;
                if Blk.Segs[SegNo].Passes >= Blk.Segs[SegNo].MaxPasses then
                begin
                  Inc(SegNo);
                  NewSeg(Blk^, SegNo);
                end;
              end;
              Passes := ReadPasses;
              while Hdr.Bit <> 0 do
              begin
                Inc(Blk.Lblock);
                if Blk.Lblock > 31 then
                  raise EJpxError.CreateAt(Hdr.Pos, SErrLblock);
              end;
              // B.10.7: one length per codeword segment touched
              repeat
                Seg := @Blk.Segs[SegNo];
                NewPasses := Seg.MaxPasses - Seg.Passes;
                if NewPasses > Passes then
                  NewPasses := Passes;
                if NewPasses < 1 then
                  NewPasses := 1;
                Bits := Blk.Lblock + FloorLog2(NewPasses);
                if Bits > 31 then
                  raise EJpxError.CreateAt(Hdr.Pos, SErrLblock);
                Len := Hdr.Bits(Bits);
                AddContrib(B, K, SegNo, NewPasses, Len);
                Dec(Passes, NewPasses);
                if Passes > 0 then
                begin
                  Inc(SegNo);
                  if SegNo > 200 then
                    raise EJpxError.CreateAt(Hdr.Pos, SErrPasses);
                  NewSeg(Blk^, SegNo);
                end;
              until Passes <= 0;
            end;
        end;
      Hdr.Align;
      // EPH (A.8.2) after the header, in the header stream
      if Cod.Eph and (Hdr.Pos + 1 < Hdr.Stop) and (Hdr.Data[Hdr.Pos] = $FF) and
         (Hdr.Data[Hdr.Pos + 1] = $92) then
        Inc(Hdr.Pos, 2);
      if not FSeparateHeaders then
        BodyPos := Hdr.Pos;

      // packet body: the contributions in header order
      for K := 0 to NContrib - 1 do
      begin
        Band := @Res.Bands[Contrib[K].Band];
        Blk := @Band.Blocks[Contrib[K].Block];
        Seg := @Blk.Segs[Contrib[K].Seg];
        Len := Contrib[K].Len;
        Avail := BodyEnd - BodyPos;
        if Avail < 0 then
          Avail := 0;
        if Len > Avail then
        begin
          Truncated := True;
          Messages.Add(-1, Format(SMsgBodyShort, [Index]));
          Len := Avail;
        end;
        if not Res.Skip then
        begin
          if Seg.Start < 0 then
            Seg.Start := Blk.DataLen;
          Append(Blk^, BodyPos, Len);
          Inc(Seg.Length, Len);
        end;
        Inc(Seg.Passes, Contrib[K].Passes);
        Inc(BodyPos, Len);
      end;
      Inc(PacketsRead);

      if (aStruct <> nil) and (Length(aPartNodes) > 0) then
      begin
        Start := PacketStart;
        FileOffset(Start);
        if PartIdx <= High(aPartNodes) then
          Node := aPartNodes[PartIdx]
        else
          Node := CJpxNoNode;
        aStruct.Add(Node, FileOffset(Start), BodyPos - Start, jskTable,
          Format('Packet c%d r%d p%d l%d', [Pk.C, Pk.R, Pk.P, Pk.L]),
          Format('%d code-block contribution(s), %d bytes', [NContrib, BodyPos - Start]),
          STxtPacket);
      end;
      if Truncated then
        Break;
    end;
  except
    on E: EJpxError do
    begin
      Truncated := True;
      Messages.Add(-1, Format('tile %d: ', [Index]) + E.Message);
    end;
  end;
  if FPacketsFull then
  begin
    Truncated := True;
    Messages.Add(-1, Format(SMsgTooManyPackets, [Index, PacketsRead]));
  end
  else if PacketsRead < PacketsTotal then
  begin
    Truncated := True;
    Messages.Add(-1, Format(SMsgTruncated, [Index, PacketsRead, PacketsTotal]));
  end;
  FBody := nil;
  FHeaders := nil;
end;

end.
