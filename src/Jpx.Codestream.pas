unit Jpx.Codestream;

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

  Codestream reader (ISO/IEC 15444-1, Annex A): main header, tile-part
  headers and the position of the packet data of every tile-part. Builds the
  coding parameters (SIZ, COD/COC, QCD/QCC, RGN, POC, PPM/PPT) as a model the
  decoder works from, and optionally a structure description of every marker
  segment with its fields.

  Precedence of coding parameters for a tile-component (A.6):
  tile COC > tile COD > main COC > main COD, and likewise
  tile QCC > tile QCD > main QCC > main QCD. }

{$I jpx.inc}

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Jpx.Types;

const
  // Marker codes (Table A.2)
  JpxSOC = $FF4F; JpxSIZ = $FF51; JpxCOD = $FF52; JpxCOC = $FF53;
  JpxTLM = $FF55; JpxPLM = $FF57; JpxPLT = $FF58; JpxQCD = $FF5C;
  JpxQCC = $FF5D; JpxRGN = $FF5E; JpxPOC = $FF5F; JpxPPM = $FF60;
  JpxPPT = $FF61; JpxCRG = $FF63; JpxCOM = $FF64; JpxSOT = $FF90;
  JpxSOP = $FF91; JpxEPH = $FF92; JpxSOD = $FF93; JpxEOC = $FFD9;
  JpxCAP = $FF50; JpxCPF = $FF59;

  // Code-block style bits (Table A.19)
  JpxCbBypass = $01;        // selective arithmetic coding bypass
  JpxCbReset = $02;         // reset context probabilities
  JpxCbTermAll = $04;       // termination on each coding pass
  JpxCbVertical = $08;      // vertically causal context
  JpxCbPredictable = $10;   // predictable termination
  JpxCbSegSymbol = $20;     // segmentation symbols
  JpxCbHT = $40;            // HTJ2K block coder (Part 15)

  // Progression orders (Table A.16)
  JpxLRCP = 0; JpxRLCP = 1; JpxRPCL = 2; JpxPCRL = 3; JpxCPRL = 4;

  CJpxMaxTiles = 65535;
  CJpxMaxLevels = 32;

type
  TJpxComponentInfo = record
    Precision: Integer;   // bits, 1..38
    Signed: Boolean;
    Dx, Dy: Integer;      // sub-sampling XRsiz/YRsiz, 1..255
  end;

  TJpxSiz = record
    Defined: Boolean;
    Rsiz: Word;
    Xsiz, Ysiz, XOsiz, YOsiz: Cardinal;
    XTsiz, YTsiz, XTOsiz, YTOsiz: Cardinal;
    Components: TArray<TJpxComponentInfo>;
    function Width: Cardinal;
    function Height: Cardinal;
    function TilesX: Cardinal;
    function TilesY: Cardinal;
    function TileCount: Cardinal;
    function ComponentCount: Integer;
  end;

  { Per-component coding style (SPcod of COD, SPcoc of COC). }
  TJpxCodingStyle = record
    Defined: Boolean;
    CustomPrecincts: Boolean;
    Levels: Integer;            // decomposition levels, 0..32
    XcbExp, YcbExp: Integer;    // code-block size 2^Exp, 2..10, sum <= 12
    BlockStyle: Byte;           // JpxCb* bits
    Reversible: Boolean;        // True = 5/3, False = 9/7
    PPx, PPy: TArray<Byte>;     // per resolution 0..Levels, 15 without custom precincts
  end;

  TJpxCod = record
    Defined: Boolean;
    Sop, Eph: Boolean;          // SOP/EPH markers may be used
    Progression: Integer;       // JpxLRCP..JpxCPRL
    Layers: Integer;
    Mct: Integer;               // 1 = component transform on components 0..2
    Style: TJpxCodingStyle;
  end;

  TJpxQuant = record
    Defined: Boolean;
    Style: Integer;             // 0 none, 1 scalar derived, 2 scalar expounded
    GuardBits: Integer;
    Steps: TArray<Word>;        // (exponent shl 11) or mantissa, per sub-band
  end;

  TJpxPoc = record
    ResStart, CompStart, LayerEnd, ResEnd, CompEnd, Order: Integer;
  end;

  { What one header (main or the headers of one tile) sets. }
  TJpxHeaderParams = record
    Cod: TJpxCod;
    Coc: TArray<TJpxCodingStyle>;   // per component
    Qcd: TJpxQuant;
    Qcc: TArray<TJpxQuant>;         // per component
    Roi: TArray<Integer>;           // RGN shift per component, -1 = none
    Poc: TArray<TJpxPoc>;
    procedure Init(aComponents: Integer);
  end;

  TJpxTilePart = record
    Tile, Part, PartCount: Integer;
    Offset: Int64;                  // SOT marker
    DataOffset, DataLength: Int64;  // packet data after SOD
  end;

  TJpxTile = record
    Seen: Boolean;
    Header: TJpxHeaderParams;
    Parts: TArray<Integer>;         // indexes into TJpxCodestream.TileParts
    PptData: TBytes;                // packet headers from PPT, in order
  end;

  TJpxCodestream = class
  private
    FData: TBytes;
    FReader: TJpxReader;
    FStruct: TJpxStructBuilder;
    FHeaderOnly: Boolean;
    function CompBytes: Integer;
    function Field(aParent: Integer; aOffset, aLength: Int64; const aName, aValue,
      aText: string): Integer;
    procedure ReadSiz(aPos, aLen: Int64; aNode: Integer);
    procedure ReadStyle(var aStyle: TJpxCodingStyle; aPos, aEnd: Int64; aNode: Integer);
    procedure ReadCod(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadCoc(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadQuant(var aQuant: TJpxQuant; aPos, aEnd: Int64; aNode: Integer);
    procedure ReadQcd(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadQcc(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadRgn(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadPoc(aPos, aLen: Int64; aNode: Integer; var aHeader: TJpxHeaderParams);
    procedure ReadOther(aCode: Word; aPos, aLen: Int64; aNode: Integer);
    function ReadSegment(aPos: Int64; aParent: Integer; aTile: Integer;
      var aHeader: TJpxHeaderParams; out aCode: Word): Int64;
    function ReadTilePart(aPos: Int64; aParent: Integer): Int64;
  public
    Siz: TJpxSiz;
    Main: TJpxHeaderParams;
    Tiles: TArray<TJpxTile>;
    TileParts: TArray<TJpxTilePart>;
    PpmData: TBytes;                // packet headers from PPM (with Nppm lengths)
    HasPpm: Boolean;
    Start, Stop: Int64;             // codestream span in the input
    EocSeen: Boolean;
    Complete: Boolean;              // read to the end without error
    Messages: TJpxMessages;
    { Reads the codestream in aData[aStart, aStop). aStruct may be nil;
      aParent = structure node to hang the segments under. aHeaderOnly stops
      at the first SOT. Never raises: problems go to Messages, Complete tells
      whether the end was reached. }
    procedure Parse(const aData: TBytes; aStart, aStop: Int64; aStruct: TJpxStructBuilder;
      aParent: Integer; aHeaderOnly: Boolean);
    { Effective parameters of a tile-component (precedence see unit header). }
    function CodingStyle(aTile, aComp: Integer): TJpxCodingStyle;
    function Quant(aTile, aComp: Integer): TJpxQuant;
    function TileCod(aTile: Integer): TJpxCod;
    function TilePoc(aTile: Integer): TArray<TJpxPoc>;
    function RoiShift(aTile, aComp: Integer): Integer;
    { The input the codestream was read from. }
    property Data: TBytes read FData;
  end;

function JpxMarkerName(aCode: Word): string;
function JpxMarkerText(aCode: Word): string;
function JpxProgressionName(aOrder: Integer): string;
function JpxBlockStyleText(aStyle: Byte): string;

implementation

resourcestring
  STxtSOC = 'Start of codestream.';
  STxtSIZ = 'Image and tile size: reference grid, tiling, components with bit depth and sub-sampling.';
  STxtCOD = 'Coding style default: progression order, quality layers, component transform, wavelet levels, code-block size, wavelet filter.';
  STxtCOC = 'Coding style of one component, overrides COD.';
  STxtTLM = 'Lengths of the tile-parts, for random access.';
  STxtPLM = 'Packet lengths of tile-parts, in the main header.';
  STxtPLT = 'Packet lengths of this tile-part.';
  STxtQCD = 'Quantization default: guard bits and step size per sub-band.';
  STxtQCC = 'Quantization of one component, overrides QCD.';
  STxtRGN = 'Region of interest: coefficients of the region are shifted up by this many bits.';
  STxtPOC = 'Progression order change: overrides the progression order for ranges of layers, resolutions and components.';
  STxtPPM = 'Packet headers of all tiles, moved into the main header.';
  STxtPPT = 'Packet headers of this tile, moved into the tile-part header.';
  STxtCRG = 'Component registration: offset of each component on the reference grid.';
  STxtCOM = 'Comment.';
  STxtSOT = 'Start of tile-part: tile index, length, part number and number of parts.';
  STxtSOP = 'Start of packet.';
  STxtEPH = 'End of packet header.';
  STxtSOD = 'Start of data: the packets of this tile-part follow.';
  STxtEOC = 'End of codestream.';
  STxtCAP = 'Extended capabilities (Part 2 and later, e.g. HTJ2K).';
  STxtCPF = 'Corresponding profile.';
  STxtUnknown = 'Marker not known to this reader.';
  STxtPart2 = 'Marker of ISO/IEC 15444-2 (extensions).';
  STxtTilePart = 'A tile-part: header markers, then packet data.';
  STxtPackets = 'Packet data: packet headers and code-block contributions.';

  SFldRsiz = 'Capabilities (profile)';
  SFldGrid = 'Image area on the reference grid';
  SFldTiles = 'Tile size and tile grid offset';
  SFldCsiz = 'Number of components';
  SFldComp = 'Bit depth, sign and sub-sampling of a component';
  SFldScod = 'Precincts, SOP and EPH markers';
  SFldProg = 'Order in which packets follow each other';
  SFldLayers = 'Number of quality layers';
  SFldMct = 'Multiple component transformation (RCT or ICT on components 0..2)';
  SFldLevels = 'Number of wavelet decomposition levels';
  SFldCb = 'Code-block width and height';
  SFldCbStyle = 'Options of the block coder';
  SFldWavelet = 'Wavelet filter';
  SFldPrecincts = 'Precinct size per resolution level (2^PPx x 2^PPy)';
  SFldComponent = 'Component index';
  SFldSqcd = 'Quantization style and guard bits';
  SFldSteps = 'Step size per sub-band (exponent, mantissa)';
  SFldIsot = 'Tile index';
  SFldPsot = 'Length of the tile-part, from SOT to the end of its data';
  SFldTPsot = 'Index of this tile-part';
  SFldTNsot = 'Number of tile-parts of the tile, 0 = not known';
  SFldRcom = 'Text (Latin-1) or binary';
  SFldIndex = 'Index of this marker segment among those of its kind';

  SErrNoSoc = 'codestream does not start with SOC';
  SErrNoSiz = 'SIZ must follow SOC';
  SErrMarker = 'marker expected, found $%.2x';
  SErrSegLen = '%s: invalid segment length %d';
  SErrSiz = 'SIZ: invalid value of %s';
  SErrTooManyTiles = 'SIZ: %d tiles, at most 65535 are allowed';
  SErrTooManyComps = 'SIZ: %d components, at most 16384 are allowed';
  SErrCod = '%s: invalid value of %s';
  SErrComp = '%s: component %d does not exist';
  SErrQuant = '%s: invalid quantization style %d';
  SErrTileIndex = 'SOT: tile %d does not exist';
  SErrSotLen = 'SOT: invalid Lsot %d';
  SErrTruncTile = 'tile-part extends beyond the end of the data (%d bytes missing)';
  SErrNoSod = 'tile-part header without SOD';
  SMsgNoEoc = 'codestream ends without EOC';
  SMsgAfterEoc = '%d bytes after EOC';
  SMsgInMain = '%s is not allowed in the main header';
  SMsgInTile = '%s is not allowed in a tile-part header';
  SMsgNotFirst = '%s in a tile-part header other than the first is ignored';
  SMsgPpmOrder = 'PPM segments out of order';
  SMsgTrunc = 'structure truncated after %d nodes';

  SValBits = '%d bit';
  SValSigned = ' signed';
  SValReversible = '5/3 reversible';
  SValIrreversible = '9/7 irreversible';
  SValNone = 'none';
  SValLayers = '%d layers';

{ ---- helpers ---------------------------------------------------------------- }

function JpxMarkerName(aCode: Word): string;
begin
  case aCode of
    JpxSOC: Result := 'SOC';
    JpxSIZ: Result := 'SIZ';
    JpxCOD: Result := 'COD';
    JpxCOC: Result := 'COC';
    JpxTLM: Result := 'TLM';
    JpxPLM: Result := 'PLM';
    JpxPLT: Result := 'PLT';
    JpxQCD: Result := 'QCD';
    JpxQCC: Result := 'QCC';
    JpxRGN: Result := 'RGN';
    JpxPOC: Result := 'POC';
    JpxPPM: Result := 'PPM';
    JpxPPT: Result := 'PPT';
    JpxCRG: Result := 'CRG';
    JpxCOM: Result := 'COM';
    JpxSOT: Result := 'SOT';
    JpxSOP: Result := 'SOP';
    JpxEPH: Result := 'EPH';
    JpxSOD: Result := 'SOD';
    JpxEOC: Result := 'EOC';
    JpxCAP: Result := 'CAP';
    JpxCPF: Result := 'CPF';
    $FF70: Result := 'DCO';
    $FF71: Result := 'VMS';
    $FF72: Result := 'DFS';
    $FF73: Result := 'ADS';
    $FF74: Result := 'MCT';
    $FF75: Result := 'MCC';
    $FF76: Result := 'NLT';
    $FF77: Result := 'MCO';
    $FF78: Result := 'CBD';
    $FF79: Result := 'ATK';
  else
    Result := '$' + IntToHex(aCode, 4);
  end;
end;

function JpxMarkerText(aCode: Word): string;
begin
  case aCode of
    JpxSOC: Result := STxtSOC;
    JpxSIZ: Result := STxtSIZ;
    JpxCOD: Result := STxtCOD;
    JpxCOC: Result := STxtCOC;
    JpxTLM: Result := STxtTLM;
    JpxPLM: Result := STxtPLM;
    JpxPLT: Result := STxtPLT;
    JpxQCD: Result := STxtQCD;
    JpxQCC: Result := STxtQCC;
    JpxRGN: Result := STxtRGN;
    JpxPOC: Result := STxtPOC;
    JpxPPM: Result := STxtPPM;
    JpxPPT: Result := STxtPPT;
    JpxCRG: Result := STxtCRG;
    JpxCOM: Result := STxtCOM;
    JpxSOT: Result := STxtSOT;
    JpxSOP: Result := STxtSOP;
    JpxEPH: Result := STxtEPH;
    JpxSOD: Result := STxtSOD;
    JpxEOC: Result := STxtEOC;
    JpxCAP: Result := STxtCAP;
    JpxCPF: Result := STxtCPF;
    $FF70..$FF79: Result := STxtPart2;
  else
    Result := STxtUnknown;
  end;
end;

function JpxProgressionName(aOrder: Integer): string;
begin
  case aOrder of
    JpxLRCP: Result := 'LRCP';
    JpxRLCP: Result := 'RLCP';
    JpxRPCL: Result := 'RPCL';
    JpxPCRL: Result := 'PCRL';
    JpxCPRL: Result := 'CPRL';
  else
    Result := IntToStr(aOrder);
  end;
end;

function JpxBlockStyleText(aStyle: Byte): string;

  procedure Add(aBit: Byte; const aName: string);
  begin
    if aStyle and aBit <> 0 then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + aName;
    end;
  end;

begin
  Result := '';
  Add(JpxCbBypass, 'bypass');
  Add(JpxCbReset, 'reset');
  Add(JpxCbTermAll, 'terminate all');
  Add(JpxCbVertical, 'vertically causal');
  Add(JpxCbPredictable, 'predictable');
  Add(JpxCbSegSymbol, 'segmentation symbols');
  Add(JpxCbHT, 'HT');
  if Result = '' then
    Result := SValNone;
end;

function CeilDiv(aA, aB: Int64): Int64; inline;
begin
  Result := (aA + aB - 1) div aB;
end;

{ ---- TJpxSiz ---------------------------------------------------------------- }

function TJpxSiz.Width: Cardinal;
begin
  Result := Xsiz - XOsiz;
end;

function TJpxSiz.Height: Cardinal;
begin
  Result := Ysiz - YOsiz;
end;

function TJpxSiz.TilesX: Cardinal;
begin
  if XTsiz = 0 then
    Result := 0
  else
    Result := CeilDiv(Int64(Xsiz) - XTOsiz, XTsiz);
end;

function TJpxSiz.TilesY: Cardinal;
begin
  if YTsiz = 0 then
    Result := 0
  else
    Result := CeilDiv(Int64(Ysiz) - YTOsiz, YTsiz);
end;

function TJpxSiz.TileCount: Cardinal;
begin
  Result := TilesX * TilesY;
end;

function TJpxSiz.ComponentCount: Integer;
begin
  Result := Length(Components);
end;

procedure TJpxHeaderParams.Init(aComponents: Integer);
var
  I: Integer;
begin
  Cod := Default(TJpxCod);
  Qcd := Default(TJpxQuant);
  SetLength(Coc, aComponents);
  SetLength(Qcc, aComponents);
  SetLength(Roi, aComponents);
  for I := 0 to aComponents - 1 do
  begin
    Coc[I] := Default(TJpxCodingStyle);
    Qcc[I] := Default(TJpxQuant);
    Roi[I] := -1;
  end;
  Poc := nil;
end;

{ ---- TJpxCodestream --------------------------------------------------------- }

function TJpxCodestream.CompBytes: Integer;
begin
  if Siz.ComponentCount < 257 then
    Result := 1
  else
    Result := 2;
end;

function TJpxCodestream.Field(aParent: Integer; aOffset, aLength: Int64; const aName,
  aValue, aText: string): Integer;
begin
  if FStruct <> nil then
    Result := FStruct.Add(aParent, aOffset, aLength, jskField, aName, aValue, aText)
  else
    Result := CJpxNoNode;
end;

procedure TJpxCodestream.ReadSiz(aPos, aLen: Int64; aNode: Integer);
var
  I, N: Integer;
  B: Byte;
  P: Int64;
  S: string;

  procedure Check(aOk: Boolean; const aName: string);
  begin
    if not aOk then
      raise EJpxError.CreateAt(aPos, Format(SErrSiz, [aName]));
  end;

begin
  FReader.Need(aPos, 38);
  Siz.Rsiz := FReader.U16(aPos);
  Siz.Xsiz := FReader.U32(aPos + 2);
  Siz.Ysiz := FReader.U32(aPos + 6);
  Siz.XOsiz := FReader.U32(aPos + 10);
  Siz.YOsiz := FReader.U32(aPos + 14);
  Siz.XTsiz := FReader.U32(aPos + 18);
  Siz.YTsiz := FReader.U32(aPos + 22);
  Siz.XTOsiz := FReader.U32(aPos + 26);
  Siz.YTOsiz := FReader.U32(aPos + 30);
  N := FReader.U16(aPos + 34);
  if (N < 1) or (N > CJpxMaxComponents) then
    raise EJpxError.CreateAt(aPos + 34, Format(SErrTooManyComps, [N]));
  if aLen <> 36 + 3 * N then
    raise EJpxError.CreateAt(aPos - 2, Format(SErrSegLen, ['SIZ', aLen + 2]));
  Check(Siz.Xsiz > Siz.XOsiz, 'Xsiz');
  Check(Siz.Ysiz > Siz.YOsiz, 'Ysiz');
  Check((Siz.XTsiz > 0) and (Siz.YTsiz > 0), 'XTsiz/YTsiz');
  Check((Siz.XTOsiz <= Siz.XOsiz) and (Siz.YTOsiz <= Siz.YOsiz), 'XTOsiz/YTOsiz');
  Check((Int64(Siz.XTOsiz) + Siz.XTsiz > Siz.XOsiz) and
    (Int64(Siz.YTOsiz) + Siz.YTsiz > Siz.YOsiz), 'XTsiz/YTsiz');
  if Int64(Siz.TilesX) * Siz.TilesY > CJpxMaxTiles then
    raise EJpxError.CreateAt(aPos + 18,
      Format(SErrTooManyTiles, [Int64(Siz.TilesX) * Siz.TilesY]));
  SetLength(Siz.Components, N);
  P := aPos + 36;
  for I := 0 to N - 1 do
  begin
    B := FReader.U8(P);
    Siz.Components[I].Precision := (B and $7F) + 1;
    Siz.Components[I].Signed := B and $80 <> 0;
    Siz.Components[I].Dx := FReader.U8(P + 1);
    Siz.Components[I].Dy := FReader.U8(P + 2);
    Check(Siz.Components[I].Precision <= 38, 'Ssiz');
    Check((Siz.Components[I].Dx > 0) and (Siz.Components[I].Dy > 0), 'XRsiz/YRsiz');
    Inc(P, 3);
  end;
  Siz.Defined := True;

  if FStruct <> nil then
  begin
    S := Format('%d x %d, %d component(s), ', [Siz.Width, Siz.Height, N]) +
      Format(SValBits, [Siz.Components[0].Precision]);
    if Siz.TileCount > 1 then
      S := S + Format(', %d x %d tiles', [Siz.TilesX, Siz.TilesY]);
    FStruct.SetValue(aNode, S);
    Field(aNode, aPos, 2, 'Rsiz', '$' + IntToHex(Siz.Rsiz, 4), SFldRsiz);
    Field(aNode, aPos + 2, 16, 'Xsiz, Ysiz, XOsiz, YOsiz',
      Format('%d, %d, %d, %d', [Siz.Xsiz, Siz.Ysiz, Siz.XOsiz, Siz.YOsiz]), SFldGrid);
    Field(aNode, aPos + 18, 16, 'XTsiz, YTsiz, XTOsiz, YTOsiz',
      Format('%d, %d, %d, %d', [Siz.XTsiz, Siz.YTsiz, Siz.XTOsiz, Siz.YTOsiz]), SFldTiles);
    Field(aNode, aPos + 34, 2, 'Csiz', IntToStr(N), SFldCsiz);
    for I := 0 to N - 1 do
    begin
      if I >= 200 then
      begin
        Field(aNode, aPos + 36 + 3 * I, 3 * (N - I), '...', Format('%d more', [N - I]), SFldComp);
        Break;
      end;
      S := Format(SValBits, [Siz.Components[I].Precision]);
      if Siz.Components[I].Signed then
        S := S + SValSigned;
      S := S + Format(', %d x %d', [Siz.Components[I].Dx, Siz.Components[I].Dy]);
      Field(aNode, aPos + 36 + 3 * I, 3, Format('Component %d', [I]), S, SFldComp);
    end;
  end;
end;

procedure TJpxCodestream.ReadStyle(var aStyle: TJpxCodingStyle; aPos, aEnd: Int64;
  aNode: Integer);
var
  I: Integer;
  B: Byte;
  S: string;
begin
  // SPcod/SPcoc: levels, xcb, ycb, style, transform, [precincts]
  if aPos + 5 > aEnd then
    raise EJpxError.CreateAt(aPos, Format(SErrSegLen, ['SPcod', aEnd - aPos]));
  aStyle.Levels := FReader.U8(aPos);
  aStyle.XcbExp := (FReader.U8(aPos + 1) and $0F) + 2;
  aStyle.YcbExp := (FReader.U8(aPos + 2) and $0F) + 2;
  aStyle.BlockStyle := FReader.U8(aPos + 3);
  B := FReader.U8(aPos + 4);
  aStyle.Reversible := B = 1;
  if aStyle.Levels > CJpxMaxLevels then
    raise EJpxError.CreateAt(aPos, Format(SErrCod, ['COD', 'levels']));
  if (aStyle.XcbExp > 10) or (aStyle.YcbExp > 10) or (aStyle.XcbExp + aStyle.YcbExp > 12) then
    raise EJpxError.CreateAt(aPos + 1, Format(SErrCod, ['COD', 'code-block size']));
  if B > 1 then
    raise EJpxError.CreateAt(aPos + 4, Format(SErrCod, ['COD', 'transformation']));
  SetLength(aStyle.PPx, aStyle.Levels + 1);
  SetLength(aStyle.PPy, aStyle.Levels + 1);
  for I := 0 to aStyle.Levels do
    if aStyle.CustomPrecincts then
    begin
      if aPos + 5 + I >= aEnd then
        raise EJpxError.CreateAt(aPos + 5 + I, Format(SErrCod, ['COD', 'precinct sizes']));
      B := FReader.U8(aPos + 5 + I);
      aStyle.PPx[I] := B and $0F;
      aStyle.PPy[I] := B shr 4;
      if (I > 0) and ((aStyle.PPx[I] = 0) or (aStyle.PPy[I] = 0)) then
        raise EJpxError.CreateAt(aPos + 5 + I, Format(SErrCod, ['COD', 'precinct sizes']));
    end
    else
    begin
      aStyle.PPx[I] := 15;
      aStyle.PPy[I] := 15;
    end;
  aStyle.Defined := True;

  if FStruct <> nil then
  begin
    Field(aNode, aPos, 1, 'Levels', IntToStr(aStyle.Levels), SFldLevels);
    Field(aNode, aPos + 1, 2, 'xcb, ycb',
      Format('%d x %d', [1 shl aStyle.XcbExp, 1 shl aStyle.YcbExp]), SFldCb);
    Field(aNode, aPos + 3, 1, 'Code-block style', JpxBlockStyleText(aStyle.BlockStyle),
      SFldCbStyle);
    if aStyle.Reversible then
      S := SValReversible
    else
      S := SValIrreversible;
    Field(aNode, aPos + 4, 1, 'Transformation', S, SFldWavelet);
    if aStyle.CustomPrecincts then
    begin
      S := '';
      for I := 0 to aStyle.Levels do
      begin
        if S <> '' then
          S := S + ', ';
        S := S + Format('%dx%d', [1 shl aStyle.PPx[I], 1 shl aStyle.PPy[I]]);
      end;
      Field(aNode, aPos + 5, aStyle.Levels + 1, 'Precincts', S, SFldPrecincts);
    end;
  end;
end;

function StyleSummary(const aStyle: TJpxCodingStyle): string;
begin
  Result := Format('%d levels, code-block %dx%d, ', [aStyle.Levels, 1 shl aStyle.XcbExp,
    1 shl aStyle.YcbExp]);
  if aStyle.Reversible then
    Result := Result + '5/3'
  else
    Result := Result + '9/7';
  if aStyle.BlockStyle <> 0 then
    Result := Result + ', ' + JpxBlockStyleText(aStyle.BlockStyle);
end;

procedure TJpxCodestream.ReadCod(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
var
  Scod: Byte;
  Cod: TJpxCod;
  S: string;
begin
  FReader.Need(aPos, 5);
  Cod := Default(TJpxCod);
  Scod := FReader.U8(aPos);
  Cod.Style.CustomPrecincts := Scod and 1 <> 0;
  Cod.Sop := Scod and 2 <> 0;
  Cod.Eph := Scod and 4 <> 0;
  Cod.Progression := FReader.U8(aPos + 1);
  Cod.Layers := FReader.U16(aPos + 2);
  Cod.Mct := FReader.U8(aPos + 4);
  if Cod.Progression > JpxCPRL then
    raise EJpxError.CreateAt(aPos + 1, Format(SErrCod, ['COD', 'progression order']));
  if Cod.Layers = 0 then
    raise EJpxError.CreateAt(aPos + 2, Format(SErrCod, ['COD', 'layers']));
  if FStruct <> nil then
  begin
    S := '';
    if Cod.Style.CustomPrecincts then
      S := 'precincts';
    if Cod.Sop then
      S := S + ' SOP';
    if Cod.Eph then
      S := S + ' EPH';
    Field(aNode, aPos, 1, 'Scod', Trim(S), SFldScod);
    Field(aNode, aPos + 1, 1, 'Progression order', JpxProgressionName(Cod.Progression),
      SFldProg);
    Field(aNode, aPos + 2, 2, 'Layers', IntToStr(Cod.Layers), SFldLayers);
    Field(aNode, aPos + 4, 1, 'MCT', IntToStr(Cod.Mct), SFldMct);
  end;
  ReadStyle(Cod.Style, aPos + 5, aPos + aLen, aNode);
  Cod.Defined := True;
  aHeader.Cod := Cod;
  if FStruct <> nil then
  begin
    S := JpxProgressionName(Cod.Progression) + ', ' + Format(SValLayers, [Cod.Layers]);
    if Cod.Mct <> 0 then
      S := S + ', MCT';
    FStruct.SetValue(aNode, S + ', ' + StyleSummary(Cod.Style));
  end;
end;

procedure TJpxCodestream.ReadCoc(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
var
  C, P: Integer;
  Style: TJpxCodingStyle;
begin
  P := CompBytes;
  if P = 1 then
    C := FReader.U8(aPos)
  else
    C := FReader.U16(aPos);
  if C >= Siz.ComponentCount then
    raise EJpxError.CreateAt(aPos, Format(SErrComp, ['COC', C]));
  Style := Default(TJpxCodingStyle);
  Style.CustomPrecincts := FReader.U8(aPos + P) and 1 <> 0;
  Field(aNode, aPos, P, 'Ccoc', IntToStr(C), SFldComponent);
  Field(aNode, aPos + P, 1, 'Scoc', IntToStr(FReader.U8(aPos + P)), SFldScod);
  ReadStyle(Style, aPos + P + 1, aPos + aLen, aNode);
  aHeader.Coc[C] := Style;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('component %d: ', [C]) + StyleSummary(Style));
end;

procedure TJpxCodestream.ReadQuant(var aQuant: TJpxQuant; aPos, aEnd: Int64;
  aNode: Integer);
var
  B: Byte;
  I, N: Integer;
  S: string;
begin
  B := FReader.U8(aPos);
  aQuant.Style := B and $1F;
  aQuant.GuardBits := B shr 5;
  if aQuant.Style > 2 then
    raise EJpxError.CreateAt(aPos, Format(SErrQuant, ['QCD', aQuant.Style]));
  if aQuant.Style = 0 then
    N := aEnd - aPos - 1
  else
    N := (aEnd - aPos - 1) div 2;
  if (N < 1) or ((aQuant.Style = 1) and (N <> 1)) or (N > 3 * CJpxMaxLevels + 1) then
    raise EJpxError.CreateAt(aPos, Format(SErrCod, ['QCD', 'number of step sizes']));
  SetLength(aQuant.Steps, N);
  for I := 0 to N - 1 do
    if aQuant.Style = 0 then
      aQuant.Steps[I] := Word(FReader.U8(aPos + 1 + I) shr 3) shl 11
    else
      aQuant.Steps[I] := FReader.U16(aPos + 1 + 2 * I);
  aQuant.Defined := True;
  if FStruct <> nil then
  begin
    case aQuant.Style of
      0: S := 'no quantization';
      1: S := 'scalar derived';
    else
      S := 'scalar expounded';
    end;
    S := S + Format(', %d guard bits', [aQuant.GuardBits]);
    Field(aNode, aPos, 1, 'Sqcd', S, SFldSqcd);
    S := '';
    for I := 0 to N - 1 do
    begin
      if I >= 16 then
      begin
        S := S + ' ...';
        Break;
      end;
      if S <> '' then
        S := S + ' ';
      if aQuant.Style = 0 then
        S := S + IntToStr(aQuant.Steps[I] shr 11)
      else
        S := S + Format('%d/%d', [aQuant.Steps[I] shr 11, aQuant.Steps[I] and $7FF]);
    end;
    Field(aNode, aPos + 1, aEnd - aPos - 1, 'SPqcd', S, SFldSteps);
  end;
end;

procedure TJpxCodestream.ReadQcd(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
begin
  ReadQuant(aHeader.Qcd, aPos, aPos + aLen, aNode);
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('style %d, %d guard bits, %d step sizes',
      [aHeader.Qcd.Style, aHeader.Qcd.GuardBits, Length(aHeader.Qcd.Steps)]));
end;

procedure TJpxCodestream.ReadQcc(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
var
  C, P: Integer;
begin
  P := CompBytes;
  if P = 1 then
    C := FReader.U8(aPos)
  else
    C := FReader.U16(aPos);
  if C >= Siz.ComponentCount then
    raise EJpxError.CreateAt(aPos, Format(SErrComp, ['QCC', C]));
  Field(aNode, aPos, P, 'Cqcc', IntToStr(C), SFldComponent);
  aHeader.Qcc[C] := Default(TJpxQuant);
  ReadQuant(aHeader.Qcc[C], aPos + P, aPos + aLen, aNode);
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('component %d: style %d, %d guard bits',
      [C, aHeader.Qcc[C].Style, aHeader.Qcc[C].GuardBits]));
end;

procedure TJpxCodestream.ReadRgn(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
var
  C, P, Shift: Integer;
begin
  P := CompBytes;
  if aLen <> P + 2 then
    raise EJpxError.CreateAt(aPos - 2, Format(SErrSegLen, ['RGN', aLen + 2]));
  if P = 1 then
    C := FReader.U8(aPos)
  else
    C := FReader.U16(aPos);
  if C >= Siz.ComponentCount then
    raise EJpxError.CreateAt(aPos, Format(SErrComp, ['RGN', C]));
  Shift := FReader.U8(aPos + P + 1);
  aHeader.Roi[C] := Shift;
  Field(aNode, aPos, P, 'Crgn', IntToStr(C), SFldComponent);
  Field(aNode, aPos + P + 1, 1, 'SPrgn', IntToStr(Shift), STxtRGN);
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('component %d, shift %d', [C, Shift]));
end;

procedure TJpxCodestream.ReadPoc(aPos, aLen: Int64; aNode: Integer;
  var aHeader: TJpxHeaderParams);
var
  P, Size, I, N, Old: Integer;
  Q: Int64;
  E: TJpxPoc;
begin
  P := CompBytes;
  Size := 5 + 2 * P;
  if (aLen = 0) or (aLen mod Size <> 0) then
    raise EJpxError.CreateAt(aPos - 2, Format(SErrSegLen, ['POC', aLen + 2]));
  N := aLen div Size;
  Old := Length(aHeader.Poc);
  SetLength(aHeader.Poc, Old + N);
  Q := aPos;
  for I := 0 to N - 1 do
  begin
    E.ResStart := FReader.U8(Q);
    if P = 1 then
    begin
      E.CompStart := FReader.U8(Q + 1);
      E.LayerEnd := FReader.U16(Q + 2);
      E.ResEnd := FReader.U8(Q + 4);
      E.CompEnd := FReader.U8(Q + 5);
      E.Order := FReader.U8(Q + 6);
    end
    else
    begin
      E.CompStart := FReader.U16(Q + 1);
      E.LayerEnd := FReader.U16(Q + 3);
      E.ResEnd := FReader.U8(Q + 5);
      E.CompEnd := FReader.U16(Q + 6);
      E.Order := FReader.U8(Q + 8);
    end;
    if E.CompEnd = 0 then
      E.CompEnd := 256;   // Table A.32: 0 means 256 with 8-bit component indexes
    if E.Order > JpxCPRL then
      raise EJpxError.CreateAt(Q, Format(SErrCod, ['POC', 'progression order']));
    aHeader.Poc[Old + I] := E;
    if (FStruct <> nil) and (I < 200) then
      FStruct.Add(aNode, Q, Size, jskTable, Format('Change %d', [I]),
        Format('%s: resolutions %d..%d, components %d..%d, layers up to %d',
        [JpxProgressionName(E.Order), E.ResStart, E.ResEnd - 1, E.CompStart, E.CompEnd - 1,
        E.LayerEnd]), STxtPOC);
    Inc(Q, Size);
  end;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('%d change(s)', [N]));
end;

procedure TJpxCodestream.ReadOther(aCode: Word; aPos, aLen: Int64; aNode: Integer);
var
  R, I, N: Integer;
  Q: Int64;
  S: string;
  B: Byte;
begin
  if FStruct = nil then
    Exit;
  case aCode of
    JpxCOM:
      begin
        R := FReader.U16(aPos);
        Field(aNode, aPos, 2, 'Rcom', IntToStr(R), SFldRcom);
        if R = 1 then
        begin
          S := '';
          N := aLen - 2;
          if N > 120 then
            N := 120;
          for I := 0 to N - 1 do
          begin
            B := FReader.U8(aPos + 2 + I);
            if B >= 32 then
              S := S + Char(B)
            else
              S := S + ' ';
          end;
          FStruct.SetValue(aNode, S);
        end
        else
          FStruct.SetValue(aNode, Format('%d bytes binary', [aLen - 2]));
      end;
    JpxPLT, JpxPLM:
      begin
        // count the variable-length entries (7 bits each, MSB = more follows)
        Field(aNode, aPos, 1, 'Z', IntToStr(FReader.U8(aPos)), SFldIndex);
        N := 0;
        Q := aPos + 1;
        while Q < aPos + aLen do
        begin
          if aCode = JpxPLM then
          begin
            // Nplm, then Nplm bytes of lengths for one tile-part
            Inc(Q, 1 + FReader.U8(Q));
            Inc(N);
          end
          else
          begin
            if FReader.U8(Q) and $80 = 0 then
              Inc(N);
            Inc(Q);
          end;
        end;
        if aCode = JpxPLM then
          FStruct.SetValue(aNode, Format('%d tile-part(s)', [N]))
        else
          FStruct.SetValue(aNode, Format('%d packet length(s)', [N]));
      end;
    JpxTLM:
      begin
        B := FReader.U8(aPos + 1);
        R := ((B shr 4) and 3) + 2 * (1 + (B shr 6) and 1);   // bytes per entry
        if R > 0 then
          FStruct.SetValue(aNode, Format('%d tile-part(s)', [(aLen - 2) div R]));
      end;
    JpxPPM, JpxPPT:
      begin
        Field(aNode, aPos, 1, 'Z', IntToStr(FReader.U8(aPos)), SFldIndex);
        FStruct.Add(aNode, aPos + 1, aLen - 1, jskData, 'Packet headers',
          Format('%d bytes', [aLen - 1]), JpxMarkerText(aCode));
        FStruct.SetValue(aNode, Format('%d bytes of packet headers', [aLen - 1]));
      end;
    JpxCRG:
      FStruct.SetValue(aNode, Format('%d component(s)', [aLen div 4]));
  end;
end;

{ Reads one marker segment at aPos (the marker), returns the position after it. }
function TJpxCodestream.ReadSegment(aPos: Int64; aParent: Integer; aTile: Integer;
  var aHeader: TJpxHeaderParams; out aCode: Word): Int64;
var
  Len: Integer;
  Node: Integer;
  Body: Int64;
  Name: string;
  Allowed: Boolean;
  Old: Integer;
begin
  if FReader.U8(aPos) <> $FF then
    raise EJpxError.CreateAt(aPos, Format(SErrMarker, [FReader.U8(aPos)]));
  aCode := FReader.U16(aPos);
  Name := JpxMarkerName(aCode);
  // markers without a segment (A.1.4): SOC, SOD, EOC, EPH and $FF30..$FF3F
  if (aCode = JpxSOC) or (aCode = JpxSOD) or (aCode = JpxEOC) or (aCode = JpxEPH) or
     ((aCode >= $FF30) and (aCode <= $FF3F)) then
  begin
    if FStruct <> nil then
      FStruct.Add(aParent, aPos, 2, jskMarker, Name, '', JpxMarkerText(aCode));
    Exit(aPos + 2);
  end;
  Len := FReader.U16(aPos + 2);
  if Len < 2 then
    raise EJpxError.CreateAt(aPos + 2, Format(SErrSegLen, [Name, Len]));
  FReader.Need(aPos + 2, Len);
  Result := aPos + 2 + Len;
  Body := aPos + 4;
  Node := CJpxNoNode;
  if FStruct <> nil then
  begin
    Node := FStruct.Add(aParent, aPos, Len + 2, jskSegment, Name, '', JpxMarkerText(aCode));
    Field(Node, aPos + 2, 2, 'L' + LowerCase(Name), IntToStr(Len), 'Length of the segment');
  end;

  // which markers may stand where (Table A.1)
  case aCode of
    JpxSIZ, JpxTLM, JpxPLM, JpxPPM, JpxCRG, JpxCAP, JpxCPF:
      Allowed := aTile < 0;
    JpxPLT, JpxPPT:
      Allowed := aTile >= 0;
  else
    Allowed := True;
  end;
  if not Allowed then
  begin
    if aTile < 0 then
      Messages.Add(aPos, Format(SMsgInMain, [Name]))
    else
      Messages.Add(aPos, Format(SMsgInTile, [Name]));
    Exit;
  end;

  case aCode of
    JpxSIZ:
      ReadSiz(Body, Len - 2, Node);
    JpxCOD:
      ReadCod(Body, Len - 2, Node, aHeader);
    JpxCOC:
      ReadCoc(Body, Len - 2, Node, aHeader);
    JpxQCD:
      ReadQcd(Body, Len - 2, Node, aHeader);
    JpxQCC:
      ReadQcc(Body, Len - 2, Node, aHeader);
    JpxRGN:
      ReadRgn(Body, Len - 2, Node, aHeader);
    JpxPOC:
      ReadPoc(Body, Len - 2, Node, aHeader);
    JpxPPM:
      begin
        if Len < 3 then
          raise EJpxError.CreateAt(aPos, Format(SErrSegLen, [Name, Len]));
        Old := Length(PpmData);
        SetLength(PpmData, Old + Len - 3);
        if Len > 3 then
          Move(FData[Body + 1], PpmData[Old], Len - 3);
        HasPpm := True;
        ReadOther(aCode, Body, Len - 2, Node);
      end;
    JpxPPT:
      begin
        if Len < 3 then
          raise EJpxError.CreateAt(aPos, Format(SErrSegLen, [Name, Len]));
        Old := Length(Tiles[aTile].PptData);
        SetLength(Tiles[aTile].PptData, Old + Len - 3);
        if Len > 3 then
          Move(FData[Body + 1], Tiles[aTile].PptData[Old], Len - 3);
        ReadOther(aCode, Body, Len - 2, Node);
      end;
  else
    ReadOther(aCode, Body, Len - 2, Node);
  end;
end;

{ Reads a tile-part from its SOT marker at aPos; returns the position after it. }
function TJpxCodestream.ReadTilePart(aPos: Int64; aParent: Integer): Int64;
var
  Lsot, Isot, TP, TN, N: Integer;
  Psot: Cardinal;
  PartEnd, P: Int64;
  Node, SotNode: Integer;
  Code: Word;
  Part: TJpxTilePart;
  First: Boolean;
  Dummy: TJpxHeaderParams;
begin
  Lsot := FReader.U16(aPos + 2);
  if Lsot <> 10 then
    raise EJpxError.CreateAt(aPos + 2, Format(SErrSotLen, [Lsot]));
  Isot := FReader.U16(aPos + 4);
  Psot := FReader.U32(aPos + 6);
  TP := FReader.U8(aPos + 10);
  TN := FReader.U8(aPos + 11);
  if Isot >= Integer(Siz.TileCount) then
    raise EJpxError.CreateAt(aPos + 4, Format(SErrTileIndex, [Isot]));
  if Psot = 0 then
  begin
    // up to EOC (only the last tile-part may do this)
    PartEnd := Stop;
    if (Stop - Start >= 2) and (FData[Stop - 2] = $FF) and (FData[Stop - 1] = $D9) then
      PartEnd := Stop - 2;
  end
  else
    PartEnd := aPos + Psot;
  if PartEnd > Stop then
  begin
    Messages.Add(aPos, Format(SErrTruncTile, [PartEnd - Stop]));
    PartEnd := Stop;
    Complete := False;
  end;
  if PartEnd < aPos + 14 then
    raise EJpxError.CreateAt(aPos + 6, Format(SErrSegLen, ['SOT', Psot]));

  Node := CJpxNoNode;
  if FStruct <> nil then
  begin
    Node := FStruct.Add(aParent, aPos, PartEnd - aPos, jskSegment,
      Format('Tile-part %d.%d', [Isot, TP]), '', STxtTilePart);
    SotNode := FStruct.Add(Node, aPos, 12, jskSegment, 'SOT',
      Format('tile %d, part %d of %d, %d bytes', [Isot, TP, TN, Psot]), STxtSOT);
    Field(SotNode, aPos + 2, 2, 'Lsot', IntToStr(Lsot), 'Length of the segment');
    Field(SotNode, aPos + 4, 2, 'Isot', IntToStr(Isot), SFldIsot);
    Field(SotNode, aPos + 6, 4, 'Psot', IntToStr(Psot), SFldPsot);
    Field(SotNode, aPos + 10, 1, 'TPsot', IntToStr(TP), SFldTPsot);
    Field(SotNode, aPos + 11, 1, 'TNsot', IntToStr(TN), SFldTNsot);
  end;

  First := not Tiles[Isot].Seen;
  if First then
  begin
    Tiles[Isot].Seen := True;
    Tiles[Isot].Header.Init(Siz.ComponentCount);
  end;

  // tile-part header up to SOD
  FReader.Init(FData, Start, PartEnd);
  try
    P := aPos + 12;
    repeat
      if P >= PartEnd then
        raise EJpxError.CreateAt(P, SErrNoSod);
      Code := FReader.U16(P);
      if (not First) and ((Code = JpxCOD) or (Code = JpxCOC) or (Code = JpxQCD) or
         (Code = JpxQCC) or (Code = JpxRGN)) then
      begin
        Messages.Add(P, Format(SMsgNotFirst, [JpxMarkerName(Code)]));
        Dummy.Init(Siz.ComponentCount);
        P := ReadSegment(P, Node, Isot, Dummy, Code);
      end
      else
        P := ReadSegment(P, Node, Isot, Tiles[Isot].Header, Code);
    until Code = JpxSOD;
  finally
    FReader.Init(FData, Start, Stop);
  end;

  Part.Tile := Isot;
  Part.Part := TP;
  Part.PartCount := TN;
  Part.Offset := aPos;
  Part.DataOffset := P;
  Part.DataLength := PartEnd - P;
  N := Length(TileParts);
  SetLength(TileParts, N + 1);
  TileParts[N] := Part;
  N := Length(Tiles[Isot].Parts);
  SetLength(Tiles[Isot].Parts, N + 1);
  Tiles[Isot].Parts[N] := Length(TileParts) - 1;
  if (FStruct <> nil) and (Part.DataLength > 0) then
    FStruct.Add(Node, P, Part.DataLength, jskData, 'Packet data',
      Format('%d bytes', [Part.DataLength]), STxtPackets);
  Result := PartEnd;
end;

procedure TJpxCodestream.Parse(const aData: TBytes; aStart, aStop: Int64;
  aStruct: TJpxStructBuilder; aParent: Integer; aHeaderOnly: Boolean);
var
  P: Int64;
  Code: Word;
begin
  FData := aData;
  FStruct := aStruct;
  FHeaderOnly := aHeaderOnly;
  if aStop > Length(aData) then
    aStop := Length(aData);
  Start := aStart;
  Stop := aStop;
  FReader.Init(aData, aStart, aStop);
  Complete := False;
  P := aStart;
  try
    if FReader.U16(P) <> JpxSOC then
      raise EJpxError.CreateAt(P, SErrNoSoc);
    P := ReadSegment(P, aParent, -1, Main, Code);
    if not FReader.Has(P, 2) or (FReader.U16(P) <> JpxSIZ) then
      raise EJpxError.CreateAt(P, SErrNoSiz);
    P := ReadSegment(P, aParent, -1, Main, Code);
    // the component arrays of the headers need Csiz
    Main.Init(Siz.ComponentCount);
    SetLength(Tiles, Siz.TileCount);
    // main header
    while True do
    begin
      if P >= Stop then
      begin
        Messages.Add(P, SMsgNoEoc);
        Exit;
      end;
      Code := FReader.U16(P);
      if (Code = JpxSOT) or (Code = JpxEOC) then
        Break;
      P := ReadSegment(P, aParent, -1, Main, Code);
    end;
    Complete := True;
    if aHeaderOnly then
      Exit;
    // tile-parts
    while P < Stop do
    begin
      if not FReader.Has(P, 2) then
        raise EJpxError.CreateAt(P, Format(SErrMarker, [FReader.U8(P)]));
      Code := FReader.U16(P);
      if Code = JpxEOC then
      begin
        if FStruct <> nil then
          FStruct.Add(aParent, P, 2, jskMarker, 'EOC', '', STxtEOC);
        EocSeen := True;
        Inc(P, 2);
        Break;
      end;
      if Code <> JpxSOT then
        raise EJpxError.CreateAt(P, Format(SErrMarker, [FReader.U8(P + 1)]));
      P := ReadTilePart(P, aParent);
    end;
    if not EocSeen then
      Messages.Add(P, SMsgNoEoc)
    else if P < Stop then
      Messages.Add(P, Format(SMsgAfterEoc, [Stop - P]));
  except
    on E: EJpxError do
    begin
      Complete := False;
      Messages.Add(E.Offset, E.Message);
      if FStruct <> nil then
        FStruct.Add(aParent, E.Offset, 0, jskError, 'Error', E.Message, '');
    end;
  end;
  if (FStruct <> nil) and FStruct.Truncated then
    Messages.Add(-1, Format(SMsgTrunc, [FStruct.Count]));
end;

function TJpxCodestream.CodingStyle(aTile, aComp: Integer): TJpxCodingStyle;
begin
  if (aComp < 0) or (aComp >= Length(Main.Coc)) then
    Exit(Default(TJpxCodingStyle));
  if (aTile >= 0) and (aTile < Length(Tiles)) and Tiles[aTile].Seen then
  begin
    if Tiles[aTile].Header.Coc[aComp].Defined then
      Exit(Tiles[aTile].Header.Coc[aComp]);
    if Tiles[aTile].Header.Cod.Defined then
      Exit(Tiles[aTile].Header.Cod.Style);
  end;
  if Main.Coc[aComp].Defined then
    Exit(Main.Coc[aComp]);
  Result := Main.Cod.Style;
end;

function TJpxCodestream.Quant(aTile, aComp: Integer): TJpxQuant;
begin
  if (aComp < 0) or (aComp >= Length(Main.Coc)) then
    Exit(Default(TJpxQuant));
  if (aTile >= 0) and (aTile < Length(Tiles)) and Tiles[aTile].Seen then
  begin
    if Tiles[aTile].Header.Qcc[aComp].Defined then
      Exit(Tiles[aTile].Header.Qcc[aComp]);
    if Tiles[aTile].Header.Qcd.Defined then
      Exit(Tiles[aTile].Header.Qcd);
  end;
  if Main.Qcc[aComp].Defined then
    Exit(Main.Qcc[aComp]);
  Result := Main.Qcd;
end;

function TJpxCodestream.TileCod(aTile: Integer): TJpxCod;
begin
  if (aTile >= 0) and (aTile < Length(Tiles)) and Tiles[aTile].Seen and
     Tiles[aTile].Header.Cod.Defined then
    Result := Tiles[aTile].Header.Cod
  else
    Result := Main.Cod;
end;

function TJpxCodestream.TilePoc(aTile: Integer): TArray<TJpxPoc>;
begin
  if (aTile >= 0) and (aTile < Length(Tiles)) and Tiles[aTile].Seen and
     (Length(Tiles[aTile].Header.Poc) > 0) then
    Result := Tiles[aTile].Header.Poc
  else
    Result := Main.Poc;
end;

function TJpxCodestream.RoiShift(aTile, aComp: Integer): Integer;
begin
  Result := -1;
  if (aComp < 0) or (aComp >= Length(Main.Roi)) then
    Exit(0);
  if (aTile >= 0) and (aTile < Length(Tiles)) and Tiles[aTile].Seen then
    Result := Tiles[aTile].Header.Roi[aComp];
  if Result < 0 then
    Result := Main.Roi[aComp];
  if Result < 0 then
    Result := 0;
end;

end.
