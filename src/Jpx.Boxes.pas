unit Jpx.Boxes;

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

  JP2/JPX file format (ISO/IEC 15444-1 Annex I, 15444-2 Annex M): walks the
  boxes, collects what the colour conversion needs (ihdr, bpcc, colr, pclr,
  cmap, cdef, res) and reads the first contiguous codestream box (jp2c)
  through TJpxCodestream. A raw codestream (starts with SOC) is accepted as
  well. }

{$I jpx.inc}

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Jpx.Types, Jpx.Codestream;

const
  // Enumerated colour spaces (Table I.10 and M.25), the common ones
  JpxCsBilevel = 0; JpxCsYCbCr1 = 1; JpxCsYCbCr2 = 3; JpxCsYCbCr3 = 4;
  JpxCsCMY = 11; JpxCsCMYK = 12; JpxCsYCCK = 13; JpxCsCIELab = 14;
  JpxCsSRGB = 16; JpxCsGray = 17; JpxCsSYCC = 18; JpxCsCIEJab = 19;
  JpxCsESRGB = 20; JpxCsROMMRGB = 21; JpxCsYPbPr60 = 22; JpxCsYPbPr50 = 23;
  JpxCsESYCC = 24;

  // Channel types in cdef (Table I.18)
  JpxChannelColor = 0; JpxChannelOpacity = 1; JpxChannelPremultOpacity = 2;

type
  TJpxPalette = record
    Entries: Integer;               // NE, 1..1024
    Columns: Integer;               // NPC, 1..255
    Precision: TArray<Byte>;        // bits per column, 1..38
    Signed: TArray<Boolean>;
    Values: TArray<Integer>;        // Entries x Columns, row by row
  end;

  TJpxChannelMap = record
    Component: Integer;             // CMP
    MapType: Integer;               // 0 = direct use, 1 = through the palette
    Column: Integer;                // PCOL
  end;

  TJpxChannelDef = record
    Channel: Integer;               // Cn
    Typ: Integer;                   // JpxChannel* or 65535 = unspecified
    Assoc: Integer;                 // 0 = whole image, 1.. = colour n, 65535 = none
  end;

  TJpxFileInfo = record
    IsJp2: Boolean;                 // box format (False = raw codestream)
    Brand: Cardinal;                // ftyp BR, e.g. 'jp2 ' or 'jpx '
    HasIhdr: Boolean;
    Width, Height: Cardinal;        // ihdr
    Components: Integer;
    Bpc: Byte;                      // 255 = see bpcc
    UnknownColorspace: Boolean;
    Bpcc: TArray<Byte>;
    ColorMethod: Integer;           // 0 = none, 1 enumerated, 2 restricted ICC, 3 any ICC, 4 vendor
    EnumCs: Cardinal;
    IccOffset, IccLength: Int64;    // ICC profile in the input (method 2/3)
    Palette: TJpxPalette;
    ChannelMap: TArray<TJpxChannelMap>;
    ChannelDefs: TArray<TJpxChannelDef>;
    CaptureDpiX, CaptureDpiY: Double;   // 0 = not given
    DisplayDpiX, DisplayDpiY: Double;
    CodestreamOffset, CodestreamLength: Int64;   // -1 = no codestream found
  end;

{ Walks aData; reads the codestream through aCodestream (header only when
  aHeaderOnly). aStruct may be nil. Never raises; returns False when no
  codestream was found. Problems go to aMessages. }
function JpxReadFile(const aData: TBytes; aCodestream: TJpxCodestream;
  aStruct: TJpxStructBuilder; aHeaderOnly: Boolean; out aInfo: TJpxFileInfo;
  var aMessages: TJpxMessages): Boolean;

function JpxColorSpaceName(aEnumCs: Cardinal): string;

implementation

resourcestring
  STxtFile = 'JPEG 2000 file.';
  STxtCodestreamOnly = 'JPEG 2000 codestream without file format boxes.';
  STxtSig = 'Signature box: identifies the file as JPEG 2000.';
  STxtFtyp = 'File type: brand, version and compatible brands.';
  STxtRreq = 'Reader requirements: features a reader must support (JPX).';
  STxtJp2h = 'JP2 header: image properties, colour space, palette and channels.';
  STxtIhdr = 'Image header: size, number of components, bit depth, compression type.';
  STxtBpcc = 'Bit depth of each component, when they differ.';
  STxtColr = 'Colour specification: enumerated colour space or ICC profile.';
  STxtPclr = 'Palette: maps one component to several colour channels.';
  STxtCmap = 'Component mapping: which component (directly or through the palette) feeds each channel.';
  STxtCdef = 'Channel definition: colour, opacity or premultiplied opacity, and their association.';
  STxtRes = 'Resolution: capture and default display resolution.';
  STxtResc = 'Capture resolution.';
  STxtResd = 'Default display resolution.';
  STxtJp2c = 'Contiguous codestream: the compressed image.';
  STxtJp2i = 'Intellectual property rights.';
  STxtXml = 'XML data, e.g. XMP metadata.';
  STxtUuid = 'Vendor-specific data identified by a UUID.';
  STxtUinf = 'UUID info: list of UUIDs and a URL for them.';
  STxtJpch = 'Codestream header (JPX).';
  STxtJplh = 'Compositing layer header (JPX).';
  STxtCgrp = 'Colour group (JPX): several colour specifications.';
  STxtFtbl = 'Fragment table (JPX): codestream stored in fragments.';
  STxtAsoc = 'Association: groups related boxes, e.g. a label with metadata.';
  STxtOther = 'Box not described by this reader.';
  STxtField = 'Length and type of the box';

  SErrBoxLen = 'box %s: invalid length %d';
  SErrBoxTrunc = 'box %s extends beyond the end of the data (%d bytes missing)';
  SErrSig = 'invalid JP2 signature';
  SErrNotJpx = 'neither a JP2 file nor a codestream';
  SErrNoCodestream = 'no codestream found';
  SErrFragments = 'codestream stored as fragments (ftbl) is not supported';
  SErrPalette = 'pclr: invalid palette (%d entries, %d columns)';
  SMsgMoreCodestreams = 'further codestreams are ignored';
  SMsgDepth = 'boxes nested too deep';

const
  BoxSig = $6A502020;  // 'jP  '
  BoxFtyp = $66747970; BoxRreq = $72726571; BoxJp2h = $6A703268;
  BoxIhdr = $69686472; BoxBpcc = $62706363; BoxColr = $636F6C72;
  BoxPclr = $70636C72; BoxCmap = $636D6170; BoxCdef = $63646566;
  BoxRes = $72657320; BoxResc = $72657363; BoxResd = $72657364;
  BoxJp2c = $6A703263; BoxJp2i = $6A703269; BoxXml = $786D6C20;
  BoxUuid = $75756964; BoxUinf = $75696E66; BoxJpch = $6A706368;
  BoxJplh = $6A706C68; BoxCgrp = $63677270; BoxFtbl = $6674626C;
  BoxAsoc = $61736F63;

function JpxColorSpaceName(aEnumCs: Cardinal): string;
begin
  case aEnumCs of
    JpxCsBilevel: Result := 'bi-level';
    JpxCsYCbCr1: Result := 'YCbCr(1)';
    JpxCsYCbCr2: Result := 'YCbCr(2)';
    JpxCsYCbCr3: Result := 'YCbCr(3)';
    9: Result := 'PhotoYCC';
    JpxCsCMY: Result := 'CMY';
    JpxCsCMYK: Result := 'CMYK';
    JpxCsYCCK: Result := 'YCCK';
    JpxCsCIELab: Result := 'CIELab';
    15: Result := 'bi-level(2)';
    JpxCsSRGB: Result := 'sRGB';
    JpxCsGray: Result := 'greyscale';
    JpxCsSYCC: Result := 'sYCC';
    JpxCsCIEJab: Result := 'CIEJab';
    JpxCsESRGB: Result := 'e-sRGB';
    JpxCsROMMRGB: Result := 'ROMM-RGB';
    JpxCsYPbPr60: Result := 'YPbPr(1125/60)';
    JpxCsYPbPr50: Result := 'YPbPr(1250/50)';
    JpxCsESYCC: Result := 'e-sYCC';
  else
    Result := IntToStr(aEnumCs);
  end;
end;

function BoxText(aType: Cardinal): string;
begin
  case aType of
    BoxSig: Result := STxtSig;
    BoxFtyp: Result := STxtFtyp;
    BoxRreq: Result := STxtRreq;
    BoxJp2h: Result := STxtJp2h;
    BoxIhdr: Result := STxtIhdr;
    BoxBpcc: Result := STxtBpcc;
    BoxColr: Result := STxtColr;
    BoxPclr: Result := STxtPclr;
    BoxCmap: Result := STxtCmap;
    BoxCdef: Result := STxtCdef;
    BoxRes: Result := STxtRes;
    BoxResc: Result := STxtResc;
    BoxResd: Result := STxtResd;
    BoxJp2c: Result := STxtJp2c;
    BoxJp2i: Result := STxtJp2i;
    BoxXml: Result := STxtXml;
    BoxUuid: Result := STxtUuid;
    BoxUinf: Result := STxtUinf;
    BoxJpch: Result := STxtJpch;
    BoxJplh: Result := STxtJplh;
    BoxCgrp: Result := STxtCgrp;
    BoxFtbl: Result := STxtFtbl;
    BoxAsoc: Result := STxtAsoc;
  else
    Result := STxtOther;
  end;
end;

function IsSuperBox(aType: Cardinal): Boolean;
begin
  Result := (aType = BoxJp2h) or (aType = BoxRes) or (aType = BoxUinf) or
    (aType = BoxJpch) or (aType = BoxJplh) or (aType = BoxCgrp) or (aType = BoxAsoc);
end;

type
  TBoxWalker = class
  private
    FData: TBytes;
    FReader: TJpxReader;
    FStruct: TJpxStructBuilder;
    FCodestream: TJpxCodestream;
    FHeaderOnly: Boolean;
    FCodestreamRead: Boolean;
    function Field(aParent: Integer; aOffset, aLength: Int64; const aName, aValue,
      aText: string): Integer;
    procedure ReadIhdr(aPos, aLen: Int64; aNode: Integer);
    procedure ReadBpcc(aPos, aLen: Int64; aNode: Integer);
    procedure ReadColr(aPos, aLen: Int64; aNode: Integer);
    procedure ReadPclr(aPos, aLen: Int64; aNode: Integer);
    procedure ReadCmap(aPos, aLen: Int64; aNode: Integer);
    procedure ReadCdef(aPos, aLen: Int64; aNode: Integer);
    procedure ReadRes(aType: Cardinal; aPos, aLen: Int64; aNode: Integer);
    procedure ReadFtyp(aPos, aLen: Int64; aNode: Integer);
  public
    Info: TJpxFileInfo;
    Messages: TJpxMessages;
    InJp2h: Boolean;
    procedure Walk(aStart, aStop: Int64; aParent, aDepth: Integer);
  end;

function TBoxWalker.Field(aParent: Integer; aOffset, aLength: Int64; const aName,
  aValue, aText: string): Integer;
begin
  if FStruct <> nil then
    Result := FStruct.Add(aParent, aOffset, aLength, jskField, aName, aValue, aText)
  else
    Result := CJpxNoNode;
end;

procedure TBoxWalker.ReadFtyp(aPos, aLen: Int64; aNode: Integer);
var
  I: Integer;
  S: string;
begin
  FReader.Need(aPos, 8);
  Info.Brand := FReader.U32(aPos);
  if FStruct = nil then
    Exit;
  Field(aNode, aPos, 4, 'BR', JpxFourCC(Info.Brand), 'Brand');
  Field(aNode, aPos + 4, 4, 'MinV', IntToStr(FReader.U32(aPos + 4)), 'Minor version');
  S := '';
  for I := 0 to (aLen - 8) div 4 - 1 do
  begin
    if S <> '' then
      S := S + ', ';
    S := S + JpxFourCC(FReader.U32(aPos + 8 + 4 * I));
  end;
  if aLen > 8 then
    Field(aNode, aPos + 8, aLen - 8, 'CL', S, 'Compatibility list');
  FStruct.SetValue(aNode, JpxFourCC(Info.Brand) + ' (' + S + ')');
end;

procedure TBoxWalker.ReadIhdr(aPos, aLen: Int64; aNode: Integer);
begin
  FReader.Need(aPos, 14);
  Info.HasIhdr := True;
  Info.Height := FReader.U32(aPos);
  Info.Width := FReader.U32(aPos + 4);
  Info.Components := FReader.U16(aPos + 8);
  Info.Bpc := FReader.U8(aPos + 10);
  Info.UnknownColorspace := FReader.U8(aPos + 12) <> 0;
  if FStruct = nil then
    Exit;
  Field(aNode, aPos, 8, 'HEIGHT, WIDTH', Format('%d, %d', [Info.Height, Info.Width]),
    'Image size in pixels');
  Field(aNode, aPos + 8, 2, 'NC', IntToStr(Info.Components), 'Number of components');
  if Info.Bpc = 255 then
    Field(aNode, aPos + 10, 1, 'BPC', 'see bpcc', 'Bit depth (bit 7 = signed), 255 = varies')
  else
    Field(aNode, aPos + 10, 1, 'BPC', IntToStr((Info.Bpc and $7F) + 1) + ' bit',
      'Bit depth (bit 7 = signed), 255 = varies');
  Field(aNode, aPos + 11, 1, 'C', IntToStr(FReader.U8(aPos + 11)), 'Compression type, 7 = JPEG 2000');
  Field(aNode, aPos + 12, 1, 'UnkC', IntToStr(FReader.U8(aPos + 12)),
    'Colour space unknown (1) or given in colr (0)');
  Field(aNode, aPos + 13, 1, 'IPR', IntToStr(FReader.U8(aPos + 13)),
    'Intellectual property box present');
  FStruct.SetValue(aNode, Format('%d x %d, %d component(s)', [Info.Width, Info.Height,
    Info.Components]));
end;

procedure TBoxWalker.ReadBpcc(aPos, aLen: Int64; aNode: Integer);
var
  I: Integer;
  S: string;
begin
  SetLength(Info.Bpcc, aLen);
  S := '';
  for I := 0 to aLen - 1 do
  begin
    Info.Bpcc[I] := FReader.U8(aPos + I);
    if I < 32 then
      S := S + IntToStr((Info.Bpcc[I] and $7F) + 1) + ' ';
  end;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Trim(S));
end;

procedure TBoxWalker.ReadColr(aPos, aLen: Int64; aNode: Integer);
var
  Meth: Integer;
  S: string;
begin
  FReader.Need(aPos, 3);
  Meth := FReader.U8(aPos);
  // only the first colour specification counts (I.5.3.3)
  if Info.ColorMethod = 0 then
  begin
    Info.ColorMethod := Meth;
    if (Meth = 1) and (aLen >= 7) then
      Info.EnumCs := FReader.U32(aPos + 3)
    else if Meth in [2, 3] then
    begin
      Info.IccOffset := aPos + 3;
      Info.IccLength := aLen - 3;
    end;
  end;
  if FStruct = nil then
    Exit;
  case Meth of
    1: S := 'enumerated';
    2: S := 'restricted ICC';
    3: S := 'any ICC';
    4: S := 'vendor';
  else
    S := IntToStr(Meth);
  end;
  Field(aNode, aPos, 1, 'METH', S, 'Specification method');
  Field(aNode, aPos + 1, 1, 'PREC', IntToStr(ShortInt(FReader.U8(aPos + 1))), 'Precedence');
  Field(aNode, aPos + 2, 1, 'APPROX', IntToStr(FReader.U8(aPos + 2)), 'Colour space approximation');
  if (Meth = 1) and (aLen >= 7) then
  begin
    Field(aNode, aPos + 3, 4, 'EnumCS', JpxColorSpaceName(FReader.U32(aPos + 3)),
      'Enumerated colour space');
    FStruct.SetValue(aNode, JpxColorSpaceName(FReader.U32(aPos + 3)));
  end
  else if Meth in [2, 3] then
  begin
    Field(aNode, aPos + 3, aLen - 3, 'PROFILE', Format('%d bytes', [aLen - 3]), 'ICC profile');
    FStruct.SetValue(aNode, Format('ICC profile, %d bytes', [aLen - 3]));
  end
  else
    FStruct.SetValue(aNode, S);
end;

procedure TBoxWalker.ReadPclr(aPos, aLen: Int64; aNode: Integer);
var
  NE, NPC, I, J, Bytes, K: Integer;
  B: Byte;
  P: Int64;
  V: Int64;
begin
  NE := FReader.U16(aPos);
  NPC := FReader.U8(aPos + 2);
  if (NE < 1) or (NE > 1024) or (NPC < 1) then
    raise EJpxError.CreateAt(aPos, Format(SErrPalette, [NE, NPC]));
  Info.Palette.Entries := NE;
  Info.Palette.Columns := NPC;
  SetLength(Info.Palette.Precision, NPC);
  SetLength(Info.Palette.Signed, NPC);
  for I := 0 to NPC - 1 do
  begin
    B := FReader.U8(aPos + 3 + I);
    Info.Palette.Precision[I] := (B and $7F) + 1;
    Info.Palette.Signed[I] := B and $80 <> 0;
    if Info.Palette.Precision[I] > 32 then
      raise EJpxError.CreateAt(aPos + 3 + I, Format(SErrPalette, [NE, NPC]));
  end;
  SetLength(Info.Palette.Values, NE * NPC);
  P := aPos + 3 + NPC;
  for J := 0 to NE - 1 do
    for I := 0 to NPC - 1 do
    begin
      Bytes := (Info.Palette.Precision[I] + 7) div 8;
      V := 0;
      for K := 0 to Bytes - 1 do
        V := (V shl 8) or FReader.U8(P + K);
      Inc(P, Bytes);
      if Info.Palette.Signed[I] and (V >= Int64(1) shl (Info.Palette.Precision[I] - 1)) then
        V := V - (Int64(1) shl Info.Palette.Precision[I]);
      Info.Palette.Values[J * NPC + I] := Integer(V);
    end;
  if FStruct <> nil then
  begin
    Field(aNode, aPos, 2, 'NE', IntToStr(NE), 'Number of palette entries');
    Field(aNode, aPos + 2, 1, 'NPC', IntToStr(NPC), 'Number of palette columns (channels)');
    Field(aNode, aPos + 3, NPC, 'B', '', 'Bit depth per column');
    Field(aNode, aPos + 3 + NPC, P - aPos - 3 - NPC, 'C', '', 'Palette entries');
    FStruct.SetValue(aNode, Format('%d entries x %d channels', [NE, NPC]));
  end;
end;

procedure TBoxWalker.ReadCmap(aPos, aLen: Int64; aNode: Integer);
var
  I, N: Integer;
  S: string;
begin
  N := aLen div 4;
  SetLength(Info.ChannelMap, N);
  S := '';
  for I := 0 to N - 1 do
  begin
    Info.ChannelMap[I].Component := FReader.U16(aPos + 4 * I);
    Info.ChannelMap[I].MapType := FReader.U8(aPos + 4 * I + 2);
    Info.ChannelMap[I].Column := FReader.U8(aPos + 4 * I + 3);
    if FStruct <> nil then
    begin
      if Info.ChannelMap[I].MapType = 1 then
        S := Format('component %d, palette column %d', [Info.ChannelMap[I].Component,
          Info.ChannelMap[I].Column])
      else
        S := Format('component %d', [Info.ChannelMap[I].Component]);
      Field(aNode, aPos + 4 * I, 4, Format('Channel %d', [I]), S, STxtCmap);
    end;
  end;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('%d channel(s)', [N]));
end;

procedure TBoxWalker.ReadCdef(aPos, aLen: Int64; aNode: Integer);
var
  I, N: Integer;
  S: string;
begin
  N := FReader.U16(aPos);
  FReader.Need(aPos + 2, 6 * N);
  SetLength(Info.ChannelDefs, N);
  for I := 0 to N - 1 do
  begin
    Info.ChannelDefs[I].Channel := FReader.U16(aPos + 2 + 6 * I);
    Info.ChannelDefs[I].Typ := FReader.U16(aPos + 4 + 6 * I);
    Info.ChannelDefs[I].Assoc := FReader.U16(aPos + 6 + 6 * I);
    if FStruct <> nil then
    begin
      case Info.ChannelDefs[I].Typ of
        JpxChannelColor: S := 'colour';
        JpxChannelOpacity: S := 'opacity';
        JpxChannelPremultOpacity: S := 'premultiplied opacity';
      else
        S := 'unspecified';
      end;
      Field(aNode, aPos + 2 + 6 * I, 6, Format('Channel %d', [Info.ChannelDefs[I].Channel]),
        Format('%s, association %d', [S, Info.ChannelDefs[I].Assoc]), STxtCdef);
    end;
  end;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('%d channel(s)', [N]));
end;

procedure TBoxWalker.ReadRes(aType: Cardinal; aPos, aLen: Int64; aNode: Integer);

  function Value(aOff: Int64; aExp: Int64): Double;
  var
    N, D: Word;
    E: ShortInt;
  begin
    N := FReader.U16(aOff);
    D := FReader.U16(aOff + 2);
    E := ShortInt(FReader.U8(aExp));
    if D = 0 then
      Result := 0
    else
      Result := N / D * Exp(E * Ln(10)) * 0.0254;   // grid points per metre -> per inch
  end;

var
  X, Y: Double;
begin
  FReader.Need(aPos, 10);
  Y := Value(aPos, aPos + 8);
  X := Value(aPos + 4, aPos + 9);
  if aType = BoxResc then
  begin
    Info.CaptureDpiX := X;
    Info.CaptureDpiY := Y;
  end
  else
  begin
    Info.DisplayDpiX := X;
    Info.DisplayDpiY := Y;
  end;
  if FStruct <> nil then
    FStruct.SetValue(aNode, Format('%.1f x %.1f dpi', [X, Y]));
end;

procedure TBoxWalker.Walk(aStart, aStop: Int64; aParent, aDepth: Integer);
var
  P, BoxLen, Header, Body, BoxEnd: Int64;
  BoxType: Cardinal;
  Node: Integer;
  Kind: TJpxStructKind;
begin
  if aDepth > 8 then
  begin
    Messages.Add(aStart, SMsgDepth);
    Exit;
  end;
  P := aStart;
  while P + 8 <= aStop do
  begin
    BoxLen := FReader.U32(P);
    BoxType := FReader.U32(P + 4);
    Header := 8;
    if BoxLen = 1 then
    begin
      BoxLen := Int64(FReader.U64(P + 8));
      Header := 16;
    end
    else if BoxLen = 0 then
      BoxLen := aStop - P;
    if BoxLen < Header then
      raise EJpxError.CreateAt(P, Format(SErrBoxLen, [JpxFourCC(BoxType), BoxLen]));
    BoxEnd := P + BoxLen;
    if BoxEnd > aStop then
    begin
      Messages.Add(P, Format(SErrBoxTrunc, [JpxFourCC(BoxType), BoxEnd - aStop]));
      BoxEnd := aStop;
    end;
    Body := P + Header;

    Node := CJpxNoNode;
    if FStruct <> nil then
    begin
      if IsSuperBox(BoxType) then
        Kind := jskSuperBox
      else
        Kind := jskBox;
      Node := FStruct.Add(aParent, P, BoxEnd - P, Kind, JpxFourCC(BoxType), '',
        BoxText(BoxType));
      Field(Node, P, Header, 'LBox, TBox', Format('%d, %s', [BoxLen, JpxFourCC(BoxType)]),
        STxtField);
    end;

    case BoxType of
      BoxSig:
        if (BoxEnd - Body < 4) or (FReader.U32(Body) <> $0D0A870A) then
          Messages.Add(P, SErrSig);
      BoxFtyp:
        ReadFtyp(Body, BoxEnd - Body, Node);
      BoxIhdr:
        if InJp2h then
          ReadIhdr(Body, BoxEnd - Body, Node);
      BoxBpcc:
        if InJp2h then
          ReadBpcc(Body, BoxEnd - Body, Node);
      BoxColr:
        if InJp2h then
          ReadColr(Body, BoxEnd - Body, Node);
      BoxPclr:
        if InJp2h then
          ReadPclr(Body, BoxEnd - Body, Node);
      BoxCmap:
        if InJp2h then
          ReadCmap(Body, BoxEnd - Body, Node);
      BoxCdef:
        if InJp2h then
          ReadCdef(Body, BoxEnd - Body, Node);
      BoxResc, BoxResd:
        ReadRes(BoxType, Body, BoxEnd - Body, Node);
      BoxJp2h:
        begin
          InJp2h := True;
          try
            Walk(Body, BoxEnd, Node, aDepth + 1);
          finally
            InJp2h := False;
          end;
        end;
      BoxJp2c:
        if not FCodestreamRead then
        begin
          FCodestreamRead := True;
          Info.CodestreamOffset := Body;
          Info.CodestreamLength := BoxEnd - Body;
          FCodestream.Parse(FData, Body, BoxEnd, FStruct, Node, FHeaderOnly);
          if FStruct <> nil then
            FStruct.SetValue(Node, Format('%d bytes', [BoxEnd - Body]));
        end
        else
          Messages.Add(P, SMsgMoreCodestreams);
      BoxFtbl:
        Messages.Add(P, SErrFragments);
    else
      if IsSuperBox(BoxType) then
        Walk(Body, BoxEnd, Node, aDepth + 1);
    end;
    P := BoxEnd;
  end;
end;

function JpxReadFile(const aData: TBytes; aCodestream: TJpxCodestream;
  aStruct: TJpxStructBuilder; aHeaderOnly: Boolean; out aInfo: TJpxFileInfo;
  var aMessages: TJpxMessages): Boolean;
var
  W: TBoxWalker;
  Root, I: Integer;
begin
  aInfo := Default(TJpxFileInfo);
  aInfo.CodestreamOffset := -1;
  aInfo.IccOffset := -1;
  W := TBoxWalker.Create;
  try
    W.FData := aData;
    W.FReader.Init(aData, 0, Length(aData));
    W.FStruct := aStruct;
    W.FCodestream := aCodestream;
    W.FHeaderOnly := aHeaderOnly;
    W.Info := aInfo;
    try
      if (Length(aData) >= 2) and (aData[0] = $FF) and (aData[1] = $4F) then
      begin
        Root := CJpxNoNode;
        if aStruct <> nil then
          Root := aStruct.Add(-1, 0, Length(aData), jskFile, 'J2K',
            Format('%d bytes', [Length(aData)]), STxtCodestreamOnly);
        W.Info.CodestreamOffset := 0;
        W.Info.CodestreamLength := Length(aData);
        W.FCodestreamRead := True;
        aCodestream.Parse(aData, 0, Length(aData), aStruct, Root, aHeaderOnly);
      end
      else if (Length(aData) >= 12) and (W.FReader.U32(0) = 12) and (W.FReader.U32(4) = BoxSig) then
      begin
        W.Info.IsJp2 := True;
        Root := CJpxNoNode;
        if aStruct <> nil then
          Root := aStruct.Add(-1, 0, Length(aData), jskFile, 'JP2',
            Format('%d bytes', [Length(aData)]), STxtFile);
        W.Walk(0, Length(aData), Root, 0);
        if (aStruct <> nil) and (W.Info.Brand <> 0) then
          aStruct.SetValue(Root, Format('%s, %d bytes', [Trim(JpxFourCC(W.Info.Brand)),
            Length(aData)]));
      end
      else
        raise EJpxError.CreateAt(0, SErrNotJpx);
    except
      on E: EJpxError do
      begin
        W.Messages.Add(E.Offset, E.Message);
        if aStruct <> nil then
          aStruct.Add(-1, E.Offset, 0, jskError, 'Error', E.Message, '');
      end;
    end;
    aInfo := W.Info;
    for I := 0 to W.Messages.Count - 1 do
      aMessages.Add(-1, W.Messages.Items[I]);
    for I := 0 to aCodestream.Messages.Count - 1 do
      aMessages.Add(-1, aCodestream.Messages.Items[I]);
    Result := aInfo.CodestreamOffset >= 0;
    if not Result then
      aMessages.Add(-1, SErrNoCodestream);
  finally
    W.Free;
  end;
end;

end.
