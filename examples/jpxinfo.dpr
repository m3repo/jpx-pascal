program jpxinfo;

{ jpx-pascal example: prints the structure of a JPEG 2000 file or codestream.

    jpxinfo <file> [-t] [-o <out.pgm|out.ppm>] [-r <levels>] [-j <threads>] [-b <planes>]

  -t adds a one-sentence explanation to every node; -o decodes the image and
  writes the first (PGM) or first three (PPM) components with 8 bit, or with
  out.pgx every component as <out>_<n>.pgx in its own bit depth; -r drops
  resolution levels; -j sets the threads for tier 1 (0 = one per processor,
  the default; 1 = none besides the main thread); -b leaves the lowest bit-planes
  of every code-block undecoded (faster, coarser; not bit-exact).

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

{ Each component as PGX (the format of the ISO/IEC 15444-4 references):
  'PG ML +|- <bits> <width> <height>', then big-endian samples. }
procedure SavePgx(const aImg: TJpxImage; const aPrefix: string);
var
  C, I, Bytes, V: Integer;
  F: TFileStream;
  Head: AnsiString;
  Buf: TBytes;
  Sign: string;
begin
  for C := 0 to High(aImg.Planes) do
    with aImg.Planes[C] do
    begin
      if Signed then
        Sign := '-'
      else
        Sign := '+';
      Head := AnsiString(Format('PG ML %s %d %d %d'#10, [Sign, Precision, Width, Height]));
      if Precision <= 8 then
        Bytes := 1
      else if Precision <= 16 then
        Bytes := 2
      else
        Bytes := 4;
      SetLength(Buf, Length(Data) * Bytes);
      for I := 0 to High(Data) do
      begin
        V := Data[I];
        case Bytes of
          1: Buf[I] := Byte(V);
          2: begin Buf[2 * I] := Byte(V shr 8); Buf[2 * I + 1] := Byte(V); end;
        else
          Buf[4 * I] := Byte(V shr 24); Buf[4 * I + 1] := Byte(V shr 16);
          Buf[4 * I + 2] := Byte(V shr 8); Buf[4 * I + 3] := Byte(V);
        end;
      end;
      F := TFileStream.Create(Format('%s_%d.pgx', [aPrefix, C]), fmCreate);
      try
        F.WriteBuffer(Head[1], Length(Head));
        if Length(Buf) > 0 then
          F.WriteBuffer(Buf[0], Length(Buf));
      finally
        F.Free;
      end;
    end;
end;

procedure SaveImage(const aData: TBytes; const aName: string; aReduce, aThreads, aDrop: Integer);
var
  Opt: TJpxOptions;
  Img: TJpxImage;
  Pix: TBytes;
  Comps, I: Integer;
  F: TFileStream;
  Head: AnsiString;
  T0: TDateTime;
begin
  Opt := TJpxOptions.Default;
  Opt.ReduceLevels := aReduce;
  Opt.Threads := aThreads;
  Opt.DropBitPlanes := aDrop;
  T0 := Now;
  JpxDecode(aData, Opt, Img);
  Writeln(Format('decode: %s, %d x %d, reduced %d, %d ms (headers %d, tier 2 %d, tier 1 %d, ' +
    'wavelet %d, output %d), %d tiles, %d packets, %d code-blocks',
    [JpxStatusName(Img.Status), Img.Width, Img.Height, Img.Reduced, Round((Now - T0) * 86400000),
    Img.Stats.MsHeaders, Img.Stats.MsTier2, Img.Stats.MsTier1, Img.Stats.MsWavelet,
    Img.Stats.MsOutput, Img.Stats.Tiles, Img.Stats.Packets, Img.Stats.CodeBlocks]));
  for I := 0 to High(Img.Messages) do
    Writeln('! ', Img.Messages[I]);
  if Length(Img.Planes) = 0 then
    Exit;
  if LowerCase(ExtractFileExt(aName)) = '.pgx' then
  begin
    SavePgx(Img, ChangeFileExt(aName, ''));
    Exit;
  end;
  if Length(Img.Planes) >= 3 then
    Comps := 3
  else
    Comps := 1;
  Pix := JpxToInterleaved8(Img, Comps);
  if Pix = nil then
  begin
    Writeln('! image too large for 8-bit output (', Img.Width, ' x ', Img.Height, ')');
    Exit;
  end;
  if Comps = 3 then
    Head := AnsiString(Format('P6'#10'%d %d'#10'255'#10, [Img.Width, Img.Height]))
  else
    Head := AnsiString(Format('P5'#10'%d %d'#10'255'#10, [Img.Width, Img.Height]));
  F := TFileStream.Create(aName, fmCreate);
  try
    F.WriteBuffer(Head[1], Length(Head));
    if Length(Pix) > 0 then
      F.WriteBuffer(Pix[0], Length(Pix));
  finally
    F.Free;
  end;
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

var
  Data: TBytes;
  Nodes: TJpxStructNodes;
  Msgs: TArray<string>;
  Info: TJpxInfo;
  I, Reduce, Threads, Drop: Integer;
  WithText: Boolean;
  OutName: string;
begin
  if ParamCount < 1 then
  begin
    Writeln('jpxinfo (jpx-pascal ', JpxVersion, ')');
    Writeln('usage: jpxinfo <file> [-t] [-o out.pgm|out.ppm] [-r levels] [-j threads] [-b planes]');
    Halt(2);
  end;
  WithText := False;
  OutName := '';
  Reduce := 0;
  Threads := 0;
  Drop := 0;
  I := 2;
  while I <= ParamCount do
  begin
    if ParamStr(I) = '-t' then
      WithText := True
    else if (ParamStr(I) = '-o') and (I < ParamCount) then
    begin
      Inc(I);
      OutName := ParamStr(I);
    end
    else if (ParamStr(I) = '-r') and (I < ParamCount) then
    begin
      Inc(I);
      Reduce := StrToIntDef(ParamStr(I), 0);
    end
    else if (ParamStr(I) = '-j') and (I < ParamCount) then
    begin
      Inc(I);
      Threads := StrToIntDef(ParamStr(I), 0);
    end
    else if (ParamStr(I) = '-b') and (I < ParamCount) then
    begin
      Inc(I);
      Drop := StrToIntDef(ParamStr(I), 0);
    end;
    Inc(I);
  end;
  try
    Data := LoadFile(ParamStr(1));
  except
    on E: Exception do
    begin
      Writeln('cannot read ', ParamStr(1), ': ', E.Message);
      Halt(2);
    end;
  end;
  if JpxReadInfo(Data, Info) then
  begin
    Write(Format('%d x %d, %d component(s)', [Info.Siz.Width, Info.Siz.Height,
      Info.Siz.ComponentCount]));
    if Info.Siz.ComponentCount > 0 then
      Write(Format(', %d bit', [Info.Siz.Components[0].Precision]));
    if Info.Cod.Defined then
    begin
      Write(', ', JpxProgressionName(Info.Cod.Progression));
      Write(Format(', %d levels', [Info.Cod.Style.Levels]));
      if Info.Cod.Style.Reversible then
        Write(', 5/3')
      else
        Write(', 9/7');
    end;
    Writeln;
  end;
  if OutName <> '' then
  begin
    SaveImage(Data, OutName, Reduce, Threads, Drop);
    Exit;
  end;
  JpxReadStructure(Data, sdMarkers, Nodes, Msgs);
  Write(JpxStructureToText(Nodes, WithText));
  for I := 0 to High(Msgs) do
    Writeln('! ', Msgs[I]);
end.
