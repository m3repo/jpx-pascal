program JpxTest;

{ jpx-pascal self test (console, Delphi and Free Pascal, no other libraries).

    JpxTest [<corpus dir> [<golden dir> [-update]]] [-pause]
    JpxTest -conformance <input dir> <baseline dir> [-pause]

  Without arguments only the built-in tests run. The corpus may also be a
  single file. With a corpus directory every
  *.jp2, *.j2k, *.j2c, *.jpx and *.jpf file in it (recursively) is read; with
  a golden directory the structure dump of each file is compared with
  <golden dir>/<name>.txt (-update writes the files instead). Each corpus file
  is also truncated and corrupted to check that nothing raises or hangs.

  -conformance decodes the ISO/IEC 15444-4 codestreams p0_01..p0_16 and
  p1_01..p1_07 (as in openjpeg-data, input/conformance) and compares every
  component with the class 1 reference (baseline/conformance, c1*.pgx) within
  the peak error and MSE limits of the OpenJPEG test suite.

  -pause waits for Enter at the end (for runs from the IDE); without it the
  program never reads from the console.

  Exit code 0 = all tests passed.

  Copyright 2026 Martin Niedergesäß. Licensed under the Apache License,
  Version 2.0 (see LICENSE). }

{$APPTYPE CONSOLE}
{$I ..\src\jpx.inc}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}   // threads for tier 1
  {$IFDEF FPC}SysUtils, Classes{$ELSE}System.SysUtils, System.Classes{$ENDIF},
  Jpx.Types in '..\src\Jpx.Types.pas',
  Jpx.Codestream in '..\src\Jpx.Codestream.pas',
  Jpx.Boxes in '..\src\Jpx.Boxes.pas',
  Jpx.Mq in '..\src\Jpx.Mq.pas',
  Jpx.Tier1 in '..\src\Jpx.Tier1.pas',
  Jpx.Tier2 in '..\src\Jpx.Tier2.pas',
  Jpx.Transform in '..\src\Jpx.Transform.pas',
  Jpx.Decoder in '..\src\Jpx.Decoder.pas';

const
  TestStand = '2026-12-09 10:11';

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Expect(const aTitle: string; aCondition: Boolean);
begin
  Inc(Checks);
  if aCondition then
    Exit;
  Inc(Failures);
  Writeln('FAIL ', aTitle);
end;

{ ---- helpers ---------------------------------------------------------------- }

type
  TByteWriter = record
    Data: TBytes;
    procedure B(aValue: Byte);
    procedure W(aValue: Word);
    procedure D(aValue: Cardinal);
    procedure S(const aText: AnsiString);
  end;

procedure TByteWriter.B(aValue: Byte);
begin
  SetLength(Data, Length(Data) + 1);
  Data[High(Data)] := aValue;
end;

procedure TByteWriter.W(aValue: Word);
begin
  B(aValue shr 8);
  B(aValue and $FF);
end;

procedure TByteWriter.D(aValue: Cardinal);
begin
  W(aValue shr 16);
  W(aValue and $FFFF);
end;

procedure TByteWriter.S(const aText: AnsiString);
var
  I: Integer;
begin
  for I := 1 to Length(aText) do
    B(Ord(aText[I]));
end;

function LoadFile(const aName: string): TBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(aName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if Length(Result) > 0 then
      F.ReadBuffer(Result[0], Length(Result));
  finally
    F.Free;
  end;
end;

procedure SaveText(const aName, aText: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.Text := aText;
    L.SaveToFile(aName);
  finally
    L.Free;
  end;
end;

function LoadText(const aName: string): string;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(aName);
    Result := L.Text;
  finally
    L.Free;
  end;
end;

function FindNode(const aNodes: TJpxStructNodes; const aName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(aNodes) do
    if aNodes[I].Name = aName then
      Exit(I);
  Result := -1;
end;

{ A small codestream: 1 component, 8 bit, 64 x 48, one tile, 9/7, 3 levels,
  one tile-part with 5 bytes of (meaningless) packet data. }
function SampleCodestream: TBytes;
var
  Wr: TByteWriter;
  I: Integer;
begin
  Wr.Data := nil;
  Wr.W(JpxSOC);
  Wr.W(JpxSIZ); Wr.W(41); Wr.W(0);
  Wr.D(64); Wr.D(48); Wr.D(0); Wr.D(0);   // Xsiz Ysiz XOsiz YOsiz
  Wr.D(64); Wr.D(48); Wr.D(0); Wr.D(0);   // XTsiz YTsiz XTOsiz YTOsiz
  Wr.W(1); Wr.B(7); Wr.B(1); Wr.B(1);
  Wr.W(JpxCOD); Wr.W(12);
  Wr.B(0); Wr.B(JpxRPCL); Wr.W(2); Wr.B(0);   // Scod, progression, layers, MCT
  Wr.B(3); Wr.B(4); Wr.B(4); Wr.B(0); Wr.B(0); // levels, 64x64, style, 9/7
  Wr.W(JpxQCD); Wr.W(3 + 2 * 10);
  Wr.B($42);
  for I := 1 to 10 do
    Wr.W($4000);
  Wr.W(JpxCOM); Wr.W(8); Wr.W(1); Wr.S('test');
  Wr.W(JpxSOT); Wr.W(10); Wr.W(0); Wr.D(12 + 2 + 5); Wr.B(0); Wr.B(1);
  Wr.W(JpxSOD);
  Wr.B(1); Wr.B(2); Wr.B(3); Wr.B(4); Wr.B(5);
  Wr.W(JpxEOC);
  Result := Wr.Data;
end;

function SampleJp2: TBytes;
var
  Wr: TByteWriter;
  Cs: TBytes;
  I: Integer;
begin
  Cs := SampleCodestream;
  Wr.Data := nil;
  Wr.D(12); Wr.S('jP  '); Wr.D($0D0A870A);
  Wr.D(20); Wr.S('ftyp'); Wr.S('jp2 '); Wr.D(0); Wr.S('jp2 ');
  Wr.D(8 + 22 + 15); Wr.S('jp2h');
  Wr.D(22); Wr.S('ihdr'); Wr.D(48); Wr.D(64); Wr.W(1); Wr.B(7); Wr.B(7); Wr.B(0); Wr.B(0);
  Wr.D(15); Wr.S('colr'); Wr.B(1); Wr.B(0); Wr.B(0); Wr.D(JpxCsGray);
  Wr.D(8 + Length(Cs)); Wr.S('jp2c');
  for I := 0 to High(Cs) do
    Wr.B(Cs[I]);
  Result := Wr.Data;
end;

{ ---- tests ------------------------------------------------------------------ }

procedure TestReader;
var
  R: TJpxReader;
  D: TBytes;
  Raised: Boolean;
begin
  D := TBytes.Create(1, 2, 3, 4, 5);
  R.Init(D, 1, 4);
  Expect('reader U16', R.U16(1) = $0203);
  Expect('reader has', R.Has(1, 3) and not R.Has(1, 4) and not R.Has(0, 1));
  Raised := False;
  try
    R.U32(1);
  except
    on E: EJpxError do
      Raised := E.Offset = 1;
  end;
  Expect('reader raises at window end', Raised);
end;

procedure TestCodestream;
var
  Cs: TJpxCodestream;
  Msgs: TJpxMessages;
  Info: TJpxFileInfo;
  Data: TBytes;
  Nodes: TJpxStructNodes;
  M: TArray<string>;
  I: Integer;
begin
  Data := SampleCodestream;
  Cs := TJpxCodestream.Create;
  try
    Expect('raw codestream read', JpxReadFile(Data, Cs, nil, False, Info, Msgs));
    Expect('raw codestream complete', Cs.Complete and Cs.EocSeen and (Msgs.Count = 0));
    Expect('siz size', (Cs.Siz.Width = 64) and (Cs.Siz.Height = 48) and (Cs.Siz.TileCount = 1));
    Expect('siz component', (Cs.Siz.ComponentCount = 1) and (Cs.Siz.Components[0].Precision = 8));
    Expect('cod', (Cs.Main.Cod.Progression = JpxRPCL) and (Cs.Main.Cod.Layers = 2) and
      (Cs.Main.Cod.Style.Levels = 3) and not Cs.Main.Cod.Style.Reversible);
    Expect('cod code-block', (Cs.Main.Cod.Style.XcbExp = 6) and (Cs.Main.Cod.Style.YcbExp = 6));
    Expect('qcd', (Cs.Main.Qcd.Style = 2) and (Cs.Main.Qcd.GuardBits = 2) and
      (Length(Cs.Main.Qcd.Steps) = 10));
    Expect('tile-part', (Length(Cs.TileParts) = 1) and (Cs.TileParts[0].DataLength = 5));
    Expect('effective style', Cs.CodingStyle(0, 0).Levels = 3);
    for I := 0 to Msgs.Count - 1 do
      Writeln('  ', Msgs.Items[I]);
  finally
    Cs.Free;
  end;

  Expect('structure read', JpxReadStructure(Data, sdMarkers, Nodes, M));
  Expect('structure has SIZ', FindNode(Nodes, 'SIZ') >= 0);
  Expect('structure has packet data', FindNode(Nodes, 'Packet data') >= 0);
  I := FindNode(Nodes, 'COM');
  Expect('comment value', (I >= 0) and (Nodes[I].Value = 'test'));

  // the same inside a JP2 file
  Data := SampleJp2;
  Expect('looks like jp2', JpxLooksLikeJpx(Data));
  Expect('jp2 structure', JpxReadStructure(Data, sdMarkers, Nodes, M));
  I := FindNode(Nodes, 'colr');
  Expect('jp2 colr', (I >= 0) and (Nodes[I].Value = 'greyscale'));
  I := FindNode(Nodes, 'SIZ');
  Expect('jp2 SIZ under jp2c', (I >= 0) and (Nodes[Nodes[I].Parent].Name = 'jp2c'));
end;

procedure TestDamaged;
var
  Data, D: TBytes;
  Nodes: TJpxStructNodes;
  M: TArray<string>;
  I: Integer;
  Ok: Boolean;
begin
  Data := SampleJp2;
  // every truncation must be handled without exception
  Ok := True;
  for I := 0 to Length(Data) - 1 do
  begin
    D := Copy(Data, 0, I);
    try
      JpxReadStructure(D, sdMarkers, Nodes, M);
    except
      Ok := False;
    end;
  end;
  Expect('truncations handled', Ok);
  // SOT with Psot beyond the end is reported, structure kept
  D := Copy(Data, 0, Length(Data) - 4);
  Expect('truncated tile-part reported', not JpxReadStructure(D, sdMarkers, Nodes, M) and
    (Length(M) > 0) and (FindNode(Nodes, 'SIZ') >= 0));
end;

procedure TestMq;
const
  // ITU-T T.88 | ISO/IEC 14492, H.2: 256 bits, one context starting in
  // state 0 with MPS 0, and what the encoder made of them
  Plain: array[0..31] of Byte = ($00, $02, $00, $51, $00, $00, $00, $C0, $03, $52, $87,
    $2A, $AA, $AA, $AA, $AA, $82, $C0, $20, $00, $FC, $D7, $9E, $F6, $BF, $7F, $ED,
    $90, $4F, $46, $A3, $BF);
  Coded: array[0..29] of Byte = ($84, $C7, $3B, $FC, $E1, $A1, $43, $04, $02, $20, $00,
    $00, $41, $0D, $BB, $86, $F4, $31, $7F, $FF, $88, $FF, $37, $47, $1A, $DB, $6A,
    $DF, $FF, $AC);
var
  Mq: TJpxMqDecoder;
  Cx: Byte;
  I, J, B: Integer;
  Ok: Boolean;
begin
  Mq.Init(@Coded[0], Length(Coded));
  Cx := 0;
  Ok := True;
  for I := 0 to High(Plain) do
  begin
    B := 0;
    for J := 0 to 7 do
      B := (B shl 1) or Mq.Decode(Cx);
    if B <> Plain[I] then
      Ok := False;
  end;
  Expect('MQ decoder: test sequence of T.88 H.2', Ok);
end;

procedure TestDecodeSample;
var
  Img: TJpxImage;
begin
  // the sample's packet data are meaningless: must not raise, gives a
  // (partial) image of the right size
  JpxDecode(SampleJp2, TJpxOptions.Default, Img);
  Expect('decode sample: size', (Img.Width = 64) and (Img.Height = 48) and
    (Length(Img.Planes) = 1));
end;

{ Damaged headers may ask for millions of packets per tile (here 65535
  layers x 5 resolutions x 3 components in each of 256 tiles with 5 bytes
  of data); tier 2 must not list more packets than the data can hold.
  Found by JpxFuzz: before, such a file took minutes. }
procedure TestManyPackets;
var
  Wr: TByteWriter;
  Img: TJpxImage;
  Opt: TJpxOptions;
  T0: TDateTime;
  I, T: Integer;
  Reported: Boolean;
begin
  Wr.Data := nil;
  Wr.W(JpxSOC);
  Wr.W(JpxSIZ); Wr.W(38 + 3 * 3); Wr.W(0);
  Wr.D(256); Wr.D(256); Wr.D(0); Wr.D(0);   // Xsiz Ysiz XOsiz YOsiz
  Wr.D(16); Wr.D(16); Wr.D(0); Wr.D(0);     // XTsiz YTsiz XTOsiz YTOsiz
  Wr.W(3);
  for I := 1 to 3 do
  begin
    Wr.B(7); Wr.B(1); Wr.B(1);
  end;
  Wr.W(JpxCOD); Wr.W(12);
  Wr.B(0); Wr.B(JpxLRCP); Wr.W(65535); Wr.B(0);  // Scod, progression, layers, MCT
  Wr.B(4); Wr.B(2); Wr.B(2); Wr.B(0); Wr.B(1);  // levels, 16x16, style, 5/3
  Wr.W(JpxQCD); Wr.W(3 + 13);
  Wr.B($40);                                   // no quantization, 2 guard bits
  for I := 1 to 13 do
    Wr.B($40);
  for T := 0 to 255 do
  begin
    Wr.W(JpxSOT); Wr.W(10); Wr.W(T); Wr.D(12 + 2 + 5); Wr.B(0); Wr.B(1);
    Wr.W(JpxSOD);
    for I := 1 to 5 do
      Wr.B(I);
  end;
  Wr.W(JpxEOC);

  Opt := TJpxOptions.Default;
  Opt.Threads := 1;
  T0 := Now;
  JpxDecode(Wr.Data, Opt, Img);
  Expect('many packets: decoded within 2 s', (Now - T0) * 86400 < 2);
  Reported := False;
  for I := 0 to High(Img.Messages) do
    if Pos('more packets than there are bytes', Img.Messages[I]) > 0 then
      Reported := True;
  Expect('many packets: reported', Reported and (Img.Status = jsPartial));
end;

{ JpxToInterleaved8 up-samples to the image grid, which sub-sampling can
  make far larger than the planes: it must stay within its limit (and not
  overflow 32 bits computing the size). Found by JpxFuzz. }
procedure TestInterleavedLimit;
var
  Img: TJpxImage;
  Pix: TBytes;
begin
  Img := Default(TJpxImage);
  Img.Width := 100000;
  Img.Height := 100000;
  SetLength(Img.Planes, 1);
  Img.Planes[0].Width := 1;
  Img.Planes[0].Height := 1;
  Img.Planes[0].Dx := 255;
  Img.Planes[0].Dy := 255;
  Img.Planes[0].Precision := 8;
  SetLength(Img.Planes[0].Data, 1);
  Pix := JpxToInterleaved8(Img, 1);
  Expect('interleaved: nil above the limit', Pix = nil);
  Img.Width := 300;
  Img.Height := 200;
  Pix := JpxToInterleaved8(Img, 1);
  Expect('interleaved: within the limit', Length(Pix) = 300 * 200);
end;

{ DropBitPlanes: same geometry, and 0 is the plain decode. }
procedure TestDropBitPlanes;
var
  Opt: TJpxOptions;
  A, B: TJpxImage;
begin
  Opt := TJpxOptions.Default;
  Expect('drop bit-planes: off by default', Opt.DropBitPlanes = 0);
  JpxDecode(SampleJp2, Opt, A);
  Opt.DropBitPlanes := 2;
  JpxDecode(SampleJp2, Opt, B);
  Expect('drop bit-planes: same size', (A.Width = B.Width) and (A.Height = B.Height) and
    (Length(A.Planes) = Length(B.Planes)));
end;

{ The shared worker threads: there after a decode with threads, gone after
  the idle time. }
procedure TestPool;
var
  Opt: TJpxOptions;
  Img: TJpxImage;
  I: Integer;
begin
  JpxPoolIdleMs := 300;
  try
    Opt := TJpxOptions.Default;
    Opt.Threads := 4;
    JpxDecode(SampleJp2, Opt, Img);
    if JpxPoolThreads = 0 then
    begin
      Writeln('  pool: no threads (no thread manager?), not tested');
      Exit;
    end;
    Expect('pool: workers stay after the decode', JpxPoolThreads >= 3);
    for I := 1 to 40 do
    begin
      Sleep(100);
      if JpxPoolThreads = 0 then
        Break;
    end;
    Expect('pool: workers end after the idle time', JpxPoolThreads = 0);
    JpxDecode(SampleJp2, Opt, Img);
    Expect('pool: started again', JpxPoolThreads >= 3);
  finally
    JpxPoolIdleMs := 30000;
  end;
end;

{ ---- conformance ------------------------------------------------------------ }

type
  TConformance = record
    Name: string;
    Reduce: Integer;
    Peak: string;      // per component, ':'-separated
    Mse: string;
  end;

const
  // limits of the OpenJPEG test suite (tests/conformance/CMakeLists.txt, class 1)
  ConfList: array[0..22] of TConformance = (
    (Name: 'p0_01'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_02'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_03'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_04'; Reduce: 0; Peak: '5:4:6'; Mse: '0.776:0.626:1.070'),
    (Name: 'p0_05'; Reduce: 0; Peak: '2:2:2:0'; Mse: '0.302:0.307:0.269:0'),
    (Name: 'p0_06'; Reduce: 0; Peak: '635:403:378:0'; Mse: '11287:6124:3968:0'),
    (Name: 'p0_07'; Reduce: 0; Peak: '0:0:0'; Mse: '0:0:0'),
    (Name: 'p0_08'; Reduce: 1; Peak: '0:0:0'; Mse: '0:0:0'),
    (Name: 'p0_09'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_10'; Reduce: 0; Peak: '0:0:0'; Mse: '0:0:0'),
    (Name: 'p0_11'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_12'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_13'; Reduce: 0; Peak: '0:0:0:0'; Mse: '0:0:0:0'),
    (Name: 'p0_14'; Reduce: 0; Peak: '0:0:0'; Mse: '0:0:0'),
    (Name: 'p0_15'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p0_16'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p1_01'; Reduce: 0; Peak: '0'; Mse: '0'),
    (Name: 'p1_02'; Reduce: 0; Peak: '5:4:6'; Mse: '0.765:0.616:1.051'),
    (Name: 'p1_03'; Reduce: 0; Peak: '2:2:1:0'; Mse: '0.3:0.210:0.200:0'),
    (Name: 'p1_04'; Reduce: 0; Peak: '624'; Mse: '3080'),
    (Name: 'p1_05'; Reduce: 0; Peak: '40:40:40'; Mse: '8.458:9.816:10.154'),
    (Name: 'p1_06'; Reduce: 0; Peak: '2:2:2'; Mse: '0.6:0.6:0.6'),
    (Name: 'p1_07'; Reduce: 0; Peak: '0:0'; Mse: '0:0'));

{ PGX: 'PG ML|LM [+|-] <bits> <w> <h>' and the samples. }
function LoadPgx(const aName: string; out aW, aH: Integer): TArray<Integer>;
var
  Data: TBytes;
  Head: string;
  Parts: TStringList;
  I, P, Bits, Nb, V: Integer;
  Signed, Big: Boolean;
begin
  Result := nil;
  Data := LoadFile(aName);
  P := 0;
  while (P < Length(Data)) and (Data[P] <> 10) do
    Inc(P);
  Head := '';
  for I := 0 to P - 1 do
    Head := Head + Char(Data[I]);
  Head := StringReplace(Head, '+', ' + ', [rfReplaceAll]);
  Head := StringReplace(Head, '-', ' - ', [rfReplaceAll]);
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := False;
    Parts.DelimitedText := Head;
    for I := Parts.Count - 1 downto 0 do
      if Parts[I] = '' then
        Parts.Delete(I);
    Big := Parts[1] = 'ML';
    I := 2;
    Signed := False;
    if (Parts[I] = '+') or (Parts[I] = '-') then
    begin
      Signed := Parts[I] = '-';
      Inc(I);
    end;
    Bits := StrToInt(Parts[I]);
    aW := StrToInt(Parts[I + 1]);
    aH := StrToInt(Parts[I + 2]);
  finally
    Parts.Free;
  end;
  if Bits <= 8 then Nb := 1 else if Bits <= 16 then Nb := 2 else Nb := 4;
  SetLength(Result, aW * aH);
  Inc(P);
  for I := 0 to aW * aH - 1 do
  begin
    V := 0;
    case Nb of
      1: V := Data[P + I];
      2: if Big then V := (Data[P + 2 * I] shl 8) or Data[P + 2 * I + 1]
         else V := (Data[P + 2 * I + 1] shl 8) or Data[P + 2 * I];
    else
      if Big then
        V := Integer((Cardinal(Data[P + 4 * I]) shl 24) or (Cardinal(Data[P + 4 * I + 1]) shl 16) or
          (Cardinal(Data[P + 4 * I + 2]) shl 8) or Data[P + 4 * I + 3]);
    end;
    if Signed and (Nb < 4) and (V >= 1 shl (Nb * 8 - 1)) then
      V := V - (1 shl (Nb * 8));
    Result[I] := V;
  end;
end;

procedure TestConformance(const aInput, aBaseline: string);
var
  I, C, W, H, J, Pae, D: Integer;
  Opt: TJpxOptions;
  Img: TJpxImage;
  Ref: TArray<Integer>;
  Peaks, Mses: TStringList;
  Mse: Double;
  RefName: string;
  Fs: TFormatSettings;
begin
  {$IFDEF FPC}
  Fs := DefaultFormatSettings;
  {$ELSE}
  Fs := TFormatSettings.Create;
  {$ENDIF}
  Fs.DecimalSeparator := '.';
  Peaks := TStringList.Create;
  Mses := TStringList.Create;
  try
    for I := 0 to High(ConfList) do
    begin
      if not FileExists(IncludeTrailingPathDelimiter(aInput) + ConfList[I].Name + '.j2k') then
      begin
        Expect('conformance: missing ' + ConfList[I].Name, False);
        Continue;
      end;
      Opt := TJpxOptions.Default;
      Opt.ReduceLevels := ConfList[I].Reduce;
      JpxDecode(LoadFile(IncludeTrailingPathDelimiter(aInput) + ConfList[I].Name + '.j2k'), Opt, Img);
      Expect('conformance ' + ConfList[I].Name + ': status ' + JpxStatusName(Img.Status),
        Img.Status = jsOk);
      Peaks.Delimiter := ':';
      Peaks.DelimitedText := ConfList[I].Peak;
      Mses.Delimiter := ':';
      Mses.DelimitedText := ConfList[I].Mse;
      for C := 0 to Peaks.Count - 1 do
      begin
        RefName := Format('%sc1%s_%d.pgx', [IncludeTrailingPathDelimiter(aBaseline),
          ConfList[I].Name, C]);
        if not FileExists(RefName) or (C > High(Img.Planes)) then
        begin
          Expect(Format('conformance %s c%d: reference or component missing',
            [ConfList[I].Name, C]), False);
          Continue;
        end;
        Ref := LoadPgx(RefName, W, H);
        if (W <> Img.Planes[C].Width) or (H <> Img.Planes[C].Height) then
        begin
          Expect(Format('conformance %s c%d: size %dx%d, reference %dx%d', [ConfList[I].Name,
            C, Img.Planes[C].Width, Img.Planes[C].Height, W, H]), False);
          Continue;
        end;
        Pae := 0;
        Mse := 0;
        for J := 0 to W * H - 1 do
        begin
          D := Abs(Img.Planes[C].Data[J] - Ref[J]);
          if D > Pae then
            Pae := D;
          Mse := Mse + 1.0 * D * D;
        end;
        Mse := Mse / (W * H);
        Writeln(Format('  %s c%d: PAE %d (limit %s), MSE %.4f (limit %s)', [ConfList[I].Name,
          C, Pae, Peaks[C], Mse, Mses[C]], Fs));
        Expect(Format('conformance %s c%d', [ConfList[I].Name, C]),
          (Pae <= StrToInt(Peaks[C])) and (Mse <= StrToFloat(Mses[C], Fs) + 1E-9));
      end;
    end;
  finally
    Peaks.Free;
    Mses.Free;
  end;
end;

{ ---- corpus ----------------------------------------------------------------- }

function MinInt(aA, aB: Integer): Integer;
begin
  if aA < aB then
    Result := aA
  else
    Result := aB;
end;

var
  RandSeed2: Cardinal = 12345;

function NextRandom(aRange: Integer): Integer;
begin
  // 64 bit, masked: no overflow even with overflow checking on ({$Q+})
  RandSeed2 := Cardinal((UInt64(RandSeed2) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((RandSeed2 shr 8) mod Cardinal(aRange));
end;

procedure FuzzFile(const aName: string; const aData: TBytes);
var
  D: TBytes;
  I, J, N: Integer;
  Nodes: TJpxStructNodes;
  M: TArray<string>;
  T0: TDateTime;
  Opt: TJpxOptions;
  Img: TJpxImage;
begin
  T0 := Now;
  Opt := TJpxOptions.Default;
  Opt.MaxMemory := 64 * 1024 * 1024;
  try
    for I := 1 to 64 do
    begin
      D := Copy(aData, 0, Int64(Length(aData)) * I div 65);
      JpxReadStructure(D, sdMarkers, Nodes, M);
      if (Length(aData) <= 64 * 1024) and (I mod 4 = 0) then
        JpxDecode(D, Opt, Img);
    end;
    for I := 1 to 200 do
    begin
      D := Copy(aData);
      N := 1 + NextRandom(8);
      for J := 1 to N do
        // the first 4 KB hold the headers, where corruption matters most
        if Length(D) > 0 then
          D[NextRandom(MinInt(Length(D), 4096))] := Byte(NextRandom(256));
      JpxReadStructure(D, sdMarkers, Nodes, M);
      // decoding too, for small files (it takes longer)
      if (Length(aData) <= 64 * 1024) and (I mod 5 = 0) then
        JpxDecode(D, Opt, Img);
    end;
  except
    on E: Exception do
      Expect('fuzz ' + aName + ': ' + E.ClassName + ' ' + E.Message, False);
  end;
  Expect('fuzz time ' + aName, (Now - T0) * 86400 < 30);
end;

procedure CollectFiles(const aDir: string; var aFiles: TStringList);
var
  Sr: TSearchRec;
  Ext: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(aDir) + '*', faAnyFile, Sr) = 0 then
  try
    repeat
      if (Sr.Name = '.') or (Sr.Name = '..') then
        Continue;
      if Sr.Attr and faDirectory <> 0 then
        CollectFiles(IncludeTrailingPathDelimiter(aDir) + Sr.Name, aFiles)
      else
      begin
        Ext := LowerCase(ExtractFileExt(Sr.Name));
        if (Ext = '.jp2') or (Ext = '.j2k') or (Ext = '.j2c') or (Ext = '.jpx') or
           (Ext = '.jpf') then
          aFiles.Add(IncludeTrailingPathDelimiter(aDir) + Sr.Name);
      end;
    until FindNext(Sr) <> 0;
  finally
    FindClose(Sr);
  end;
end;

{ Tier 1 in several threads must give the same image as in one. }
procedure TestThreads(const aName: string; const aData: TBytes);
var
  Opt: TJpxOptions;
  A, B: TJpxImage;
  C: Integer;
  Same: Boolean;
begin
  Opt := TJpxOptions.Default;
  Opt.Threads := 1;
  JpxDecode(aData, Opt, A);
  Opt.Threads := 4;
  JpxDecode(aData, Opt, B);
  Same := (A.Status = B.Status) and (Length(A.Planes) = Length(B.Planes)) and
    (Length(A.Messages) = Length(B.Messages));
  if Same then
    for C := 0 to High(A.Planes) do
      if (Length(A.Planes[C].Data) <> Length(B.Planes[C].Data)) or ((Length(A.Planes[C].Data) > 0) and
         not CompareMem(@A.Planes[C].Data[0], @B.Planes[C].Data[0],
         Length(A.Planes[C].Data) * SizeOf(Integer))) then
        Same := False;
  Expect('threads ' + aName + ': same image with 1 and 4 threads', Same);
end;

procedure TestCorpus(const aDir, aGolden: string; aUpdate: Boolean);
var
  Files: TStringList;
  I, J: Integer;
  Data: TBytes;
  Nodes: TJpxStructNodes;
  M: TArray<string>;
  Text, Gold, GoldName: string;
  Ok: Boolean;
begin
  Files := TStringList.Create;
  try
    if FileExists(aDir) then
      Files.Add(aDir)
    else if DirectoryExists(aDir) then
      CollectFiles(aDir, Files)
    else
    begin
      Expect('corpus: neither a file nor a directory: ' + aDir, False);
      Exit;
    end;
    Files.Sort;
    Writeln(Files.Count, ' corpus file(s) in ', aDir);
    Expect('corpus: no JPEG 2000 files (*.jp2, *.j2k, *.j2c, *.jpx, *.jpf) in ' + aDir,
      Files.Count > 0);
    for I := 0 to Files.Count - 1 do
    begin
      Data := LoadFile(Files[I]);
      Ok := JpxReadStructure(Data, sdMarkers, Nodes, M);
      Text := JpxStructureToText(Nodes, False);
      for J := 0 to High(M) do
        Text := Text + '! ' + M[J] + sLineBreak;
      if not Ok then
        Writeln('  incomplete: ', ExtractFileName(Files[I]), ' (', Length(M), ' message(s))');
      if aGolden <> '' then
      begin
        GoldName := IncludeTrailingPathDelimiter(aGolden) + ExtractFileName(Files[I]) + '.txt';
        if aUpdate or not FileExists(GoldName) then
          SaveText(GoldName, Text)
        else
        begin
          Gold := LoadText(GoldName);
          Expect('golden ' + ExtractFileName(Files[I]),
            AdjustLineBreaks(Gold) = AdjustLineBreaks(Text));
        end;
      end;
      if Length(Data) <= 1024 * 1024 then
        TestThreads(ExtractFileName(Files[I]), Data);
      if Length(Data) <= 4 * 1024 * 1024 then
        FuzzFile(ExtractFileName(Files[I]), Data);
    end;
  finally
    Files.Free;
  end;
end;

var
  Args: TArray<string>;
  Golden: string;
  Pause: Boolean;
  I: Integer;
begin
  Pause := False;
  Args := nil;
  for I := 1 to ParamCount do
    if SameText(ParamStr(I), '-pause') then
      Pause := True
    else
    begin
      SetLength(Args, Length(Args) + 1);
      Args[High(Args)] := ParamStr(I);
    end;
  TestReader;
  TestCodestream;
  TestDamaged;
  TestMq;
  TestDecodeSample;
  TestManyPackets;
  TestInterleavedLimit;
  TestDropBitPlanes;
  TestPool;
  if (Length(Args) >= 3) and (Args[0] = '-conformance') then
    TestConformance(Args[1], Args[2])
  else if Length(Args) >= 1 then
  begin
    Golden := '';
    if Length(Args) >= 2 then
      Golden := Args[1];
    TestCorpus(Args[0], Golden, (Length(Args) >= 3) and (Args[2] = '-update'));
  end;
  if Failures = 0 then
    Writeln(Format('JpxTest [Stand %s]: ALL TESTS OK (%d checks)', [TestStand, Checks]))
  else
    Writeln(Format('JpxTest [Stand %s]: %d of %d checks FAILED', [TestStand, Failures, Checks]));
  if Pause then
    Readln;
  if Failures > 0 then
    Halt(1);

end.
