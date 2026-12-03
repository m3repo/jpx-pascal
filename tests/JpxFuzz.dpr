program JpxFuzz;

{ jpx-pascal fuzzer: damages JPEG 2000 files at random and feeds them to all
  public functions, for as long as it is told to.

    JpxFuzz <corpus> [-seconds <n>] [-seed <n>] [-out <dir>] [-hang <s>]
    JpxFuzz <corpus> -seed <n> -case <n> [-out <dir>]

  <corpus> is a file or a directory with *.jp2, *.j2k, *.j2c, *.jpx, *.jpf
  files (recursively), e.g. openjpeg-data/input/conformance. Every case
  takes one file, applies one to three mutations (bit flips, random bytes,
  extreme values in length and size fields, truncation, deleted, repeated
  or moved chunks, the head of one file with the tail of another) and runs
  JpxReadInfo, JpxReadStructure (with packets), JpxStructureToText and
  JpxDecode with random options (reduction, bit-planes, threads, limits).

  Findings:
  - an exception out of a public function (with range and overflow checks
    on, as in build-fpc.sh, this includes out-of-range indexes and
    overflows; access violations too)
  - a decoded image whose planes do not have Width * Height samples or
    whose samples are outside the range of their precision
  - a case that takes longer than -hang seconds (default 20); a watchdog
    thread saves it while it still runs
  Each finding is written to <out> (default: fuzz-out) as
  case-<seed>-<case>.<ext> with a .txt beside it. A case is fully determined
  by the seed and its number: -case repeats exactly that one.

  Without -seconds the fuzzer runs until it is stopped (Ctrl+C). Exit code
  0 = no findings, 1 = findings, 2 = wrong arguments.

  Copyright 2026 Martin Niedergesäß. Licensed under the Apache License,
  Version 2.0 (see LICENSE). }

{$APPTYPE CONSOLE}
{$I ..\src\jpx.inc}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}   // threads for tier 1
  {$IFDEF FPC}SysUtils, Classes, SyncObjs{$ELSE}System.SysUtils, System.Classes,
  System.SyncObjs{$ENDIF},
  Jpx.Types in '..\src\Jpx.Types.pas',
  Jpx.Codestream in '..\src\Jpx.Codestream.pas',
  Jpx.Boxes in '..\src\Jpx.Boxes.pas',
  Jpx.Mq in '..\src\Jpx.Mq.pas',
  Jpx.Tier1 in '..\src\Jpx.Tier1.pas',
  Jpx.Tier2 in '..\src\Jpx.Tier2.pas',
  Jpx.Transform in '..\src\Jpx.Transform.pas',
  Jpx.Decoder in '..\src\Jpx.Decoder.pas';

type
  { Small, fast and the same on every compiler: xorshift64*. }
  TFuzzRandom = record
    State: UInt64;
    procedure Init(aSeed: UInt64);
    function Next: UInt64;
    function Below(aRange: Integer): Integer;
  end;

  TWatchdog = class(TThread)
  protected
    procedure Execute; override;
  end;

  TCorpusFile = record
    Name: string;
    Data: TBytes;
  end;

var
  Corpus: TArray<TCorpusFile>;
  OutDir: string;
  Seed: Int64;
  HangMs: Int64 = 20000;
  Findings: Integer = 0;

  // shared with the watchdog, under Lock
  Lock: TCriticalSection;
  CaseStart: Int64;          // 0 = no case running
  CaseNo: Int64;
  CaseData: TBytes;
  CaseFile: string;
  CaseOptions: string;
  CaseSaved: Boolean;

function Ticks: Int64;
begin
  {$IFDEF FPC}
  Result := Int64(GetTickCount64);
  {$ELSE}
  Result := Int64(TThread.GetTickCount64);
  {$ENDIF}
end;

{ ---- random ------------------------------------------------------------------ }

// the generator multiplies modulo 2^64: no overflow or range checks here
{$IFOPT Q+}{$DEFINE FUZZ_Q}{$ENDIF}
{$IFOPT R+}{$DEFINE FUZZ_R}{$ENDIF}
{$Q-}{$R-}

{ splitmix64: neighbouring seeds give unrelated states }
function Mix(aValue: UInt64): UInt64;
begin
  Result := aValue + UInt64($9E3779B97F4A7C15);
  Result := (Result xor (Result shr 30)) * UInt64($BF58476D1CE4E5B9);
  Result := (Result xor (Result shr 27)) * UInt64($94D049BB133111EB);
  Result := Result xor (Result shr 31);
end;

procedure TFuzzRandom.Init(aSeed: UInt64);
begin
  State := Mix(aSeed);
  if State = 0 then
    State := 1;
end;

{ xorshift64* }
function TFuzzRandom.Next: UInt64;
begin
  State := State xor (State shr 12);
  State := State xor (State shl 25);
  State := State xor (State shr 27);
  Result := State * UInt64($2545F4914F6CDD1D);
end;

function CaseSeed(aSeed, aCase: Int64): UInt64;
begin
  Result := Mix(UInt64(aSeed)) xor UInt64(aCase);
end;

{$IFDEF FUZZ_Q}{$Q+}{$ENDIF}
{$IFDEF FUZZ_R}{$R+}{$ENDIF}

function TFuzzRandom.Below(aRange: Integer): Integer;
begin
  if aRange <= 1 then
    Result := 0
  else
    Result := Integer((Next shr 1) mod UInt64(aRange));
end;

function MinInt(aA, aB: Integer): Integer;
begin
  if aA < aB then
    Result := aA
  else
    Result := aB;
end;

{ ---- files ------------------------------------------------------------------- }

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

procedure SaveFile(const aName: string; const aData: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(aName, fmCreate);
  try
    if Length(aData) > 0 then
      F.WriteBuffer(aData[0], Length(aData));
  finally
    F.Free;
  end;
end;

procedure CollectFiles(const aDir: string; aFiles: TStringList);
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

procedure LoadCorpus(const aPath: string);
var
  Files: TStringList;
  I: Integer;
begin
  Files := TStringList.Create;
  try
    if FileExists(aPath) then
      Files.Add(aPath)
    else if DirectoryExists(aPath) then
      CollectFiles(aPath, Files);
    Files.Sort;   // the same order everywhere: cases stay reproducible
    SetLength(Corpus, Files.Count);
    for I := 0 to Files.Count - 1 do
    begin
      Corpus[I].Name := ExtractFileName(Files[I]);
      Corpus[I].Data := LoadFile(Files[I]);
    end;
  finally
    Files.Free;
  end;
end;

{ Saves the case and a description beside it; called by the main thread and
  by the watchdog. }
procedure SaveFinding(aCase: Int64; const aFile, aOptions: string; const aData: TBytes;
  const aWhat: string);
var
  Base: string;
  L: TStringList;
begin
  ForceDirectories(OutDir);
  Base := IncludeTrailingPathDelimiter(OutDir) + Format('case-%d-%d', [Seed, aCase]);
  SaveFile(Base + ExtractFileExt(aFile), aData);
  L := TStringList.Create;
  try
    L.Add(aWhat);
    L.Add('source file: ' + aFile);
    L.Add('options: ' + aOptions);
    L.Add(Format('repeat: JpxFuzz <corpus> -seed %d -case %d', [Seed, aCase]));
    L.SaveToFile(Base + '.txt');
  finally
    L.Free;
  end;
  Writeln(Format('FINDING case %d (%s): %s', [aCase, aFile, aWhat]));
end;

{ ---- mutations --------------------------------------------------------------- }

const
  Extremes: array[0..9] of Cardinal = (0, 1, 2, $7F, $80, $FF, $7FFF, $8000, $FFFF,
    $FFFFFFFF);

procedure PutBig(var aData: TBytes; aPos, aBytes: Integer; aValue: Cardinal);
var
  I: Integer;
begin
  for I := aBytes - 1 downto 0 do
  begin
    if (aPos + I >= 0) and (aPos + I < Length(aData)) then
      aData[aPos + I] := Byte(aValue);
    aValue := aValue shr 8;
  end;
end;

{ A position, more often in the first 4 KB (headers) than in the data. }
function SomePos(var R: TFuzzRandom; const aData: TBytes): Integer;
begin
  if (Length(aData) > 4096) and (R.Below(10) < 7) then
    Result := R.Below(4096)
  else
    Result := R.Below(Length(aData));
end;

{ The position right after a marker (FF xx) or box type near aPos, so that
  length and size fields get hit; -1 if there is none. }
function FieldPos(var R: TFuzzRandom; const aData: TBytes): Integer;
var
  I, Start: Integer;
begin
  Result := -1;
  if Length(aData) < 4 then
    Exit;
  Start := SomePos(R, aData);
  for I := Start to Length(aData) - 3 do
    if (aData[I] = $FF) and (aData[I + 1] >= $4F) and (aData[I + 1] <= $93) then
      Exit(I + 2);
end;

{ Every random number is drawn in a statement of its own: the order in which
  a compiler evaluates the arguments of a call is not fixed, and the cases
  must be the same with Delphi and Free Pascal. }
procedure Mutate(var R: TFuzzRandom; var aData: TBytes; aFile: Integer);
var
  I, N, P, Q, Len, Bytes: Integer;
  Value: Cardinal;
  Chunk, Other: TBytes;
begin
  if Length(aData) = 0 then
    Exit;
  case R.Below(9) of
    0: // flip single bits
      for I := 1 to 1 + R.Below(8) do
      begin
        P := SomePos(R, aData);
        aData[P] := aData[P] xor Byte(1 shl R.Below(8));
      end;
    1: // random bytes
      for I := 1 to 1 + R.Below(16) do
      begin
        P := SomePos(R, aData);
        aData[P] := Byte(R.Below(256));
      end;
    2: // extreme value somewhere
      begin
        P := SomePos(R, aData);
        Bytes := 1 + R.Below(4);
        Value := Extremes[R.Below(Length(Extremes))];
        PutBig(aData, P, Bytes, Value);
      end;
    3: // extreme value in a marker segment (length, sizes, counts)
      begin
        P := FieldPos(R, aData);
        if P >= 0 then
        begin
          P := P + 2 * R.Below(8);
          Bytes := 2 + 2 * R.Below(2);
          Value := Extremes[R.Below(Length(Extremes))];
          PutBig(aData, P, Bytes, Value);
        end;
      end;
    4: // truncate
      SetLength(aData, R.Below(Length(aData)));
    5: // delete a chunk
      begin
        P := R.Below(Length(aData));
        Len := 1 + R.Below(MinInt(Length(aData) - P, 1 + R.Below(4096)));
        Delete(aData, P, Len);
      end;
    6: // repeat a chunk somewhere else
      begin
        P := R.Below(Length(aData));
        Len := 1 + R.Below(MinInt(Length(aData) - P, 1 + R.Below(1024)));
        Chunk := Copy(aData, P, Len);
        Insert(Chunk, aData, R.Below(Length(aData) + 1));
      end;
    7: // overwrite a chunk with another part of the file
      begin
        P := R.Below(Length(aData));
        Q := R.Below(Length(aData));
        Len := MinInt(1 + R.Below(512), MinInt(Length(aData) - P, Length(aData) - Q));
        Move(aData[P], aData[Q], Len);
      end;
    8: // head of this file, tail of another
      begin
        N := R.Below(Length(Corpus));
        if N = aFile then
          N := (N + 1) mod Length(Corpus);
        Other := Corpus[N].Data;
        if Length(Other) > 0 then
        begin
          P := R.Below(Length(aData));
          Q := R.Below(Length(Other));
          SetLength(aData, P + Length(Other) - Q);
          Move(Other[Q], aData[P], Length(Other) - Q);
        end;
      end;
  end;
end;

{ ---- checks ------------------------------------------------------------------ }

function CheckImage(const aImg: TJpxImage): string;
var
  C, I: Integer;
  Lo, Hi: Int64;
begin
  Result := '';
  for C := 0 to High(aImg.Planes) do
    with aImg.Planes[C] do
    begin
      if Int64(Length(Data)) <> Int64(Width) * Height then
        Exit(Format('plane %d: %d samples for %d x %d', [C, Length(Data), Width, Height]));
      if (Precision < 1) or (Precision > 31) then
        Exit(Format('plane %d: precision %d', [C, Precision]));
      if Signed then
      begin
        Lo := -(Int64(1) shl (Precision - 1));
        Hi := (Int64(1) shl (Precision - 1)) - 1;
      end
      else
      begin
        Lo := 0;
        Hi := (Int64(1) shl Precision) - 1;
      end;
      for I := 0 to High(Data) do
        if (Data[I] < Lo) or (Data[I] > Hi) then
          Exit(Format('plane %d: sample %d at %d outside %d..%d', [C, Data[I], I, Lo, Hi]));
    end;
end;

{ ---- one case ---------------------------------------------------------------- }

procedure RunCase(aCase: Int64; aSaveAlways: Boolean);
var
  R: TFuzzRandom;
  FileNo, I: Integer;
  Data: TBytes;
  Info: TJpxInfo;
  Nodes: TJpxStructNodes;
  Msgs: TArray<string>;
  Opt: TJpxOptions;
  Img: TJpxImage;
  Problem, Options: string;
begin
  R.Init(CaseSeed(Seed, aCase));
  FileNo := R.Below(Length(Corpus));
  Data := Copy(Corpus[FileNo].Data);
  for I := 1 to 1 + R.Below(3) do
    Mutate(R, Data, FileNo);

  Opt := TJpxOptions.Default;
  Opt.MaxMemory := 256 * 1024 * 1024;
  if R.Below(4) = 0 then
    Opt.MaxPixels := 1 + R.Below(1000000);
  if R.Below(4) = 0 then
    Opt.ReduceLevels := R.Below(6);
  if R.Below(4) = 0 then
    Opt.DropBitPlanes := R.Below(8);
  if R.Below(2) = 0 then
    Opt.Threads := 1;
  Options := Format('MaxPixels %d, ReduceLevels %d, DropBitPlanes %d, Threads %d',
    [Opt.MaxPixels, Opt.ReduceLevels, Opt.DropBitPlanes, Opt.Threads]);

  Lock.Enter;
  try
    CaseNo := aCase;
    CaseData := Data;
    CaseFile := Corpus[FileNo].Name;
    CaseOptions := Options;
    CaseSaved := False;
    CaseStart := Ticks;
  finally
    Lock.Leave;
  end;

  Problem := '';
  try
    JpxReadInfo(Data, Info);
    if R.Below(4) = 0 then
      JpxReadStructure(Data, sdPackets, Nodes, Msgs)
    else
      JpxReadStructure(Data, sdMarkers, Nodes, Msgs);
    JpxStructureToText(Nodes, True);
    if JpxDecode(Data, Opt, Img) then
    begin
      Problem := CheckImage(Img);
      if (Problem = '') and (Length(Img.Planes) > 0) then
        JpxToInterleaved8(Img, 1 + R.Below(MinInt(4, Length(Img.Planes))));
    end;
  except
    on E: Exception do
      Problem := 'exception ' + E.ClassName + ': ' + E.Message;
  end;

  Lock.Enter;
  try
    CaseStart := 0;
    if CaseSaved then   // the watchdog found it slow
      Inc(Findings);
  finally
    Lock.Leave;
  end;

  if Problem <> '' then
  begin
    Inc(Findings);
    SaveFinding(aCase, Corpus[FileNo].Name, Options, Data, Problem);
  end
  else if aSaveAlways then
  begin
    ForceDirectories(OutDir);
    SaveFile(IncludeTrailingPathDelimiter(OutDir) + Format('case-%d-%d', [Seed, aCase]) +
      ExtractFileExt(Corpus[FileNo].Name), Data);
    Writeln(Format('case %d (%s, %d bytes, %s): no problem, saved to %s', [aCase,
      Corpus[FileNo].Name, Length(Data), Options, OutDir]));
  end;
end;

{ ---- watchdog ---------------------------------------------------------------- }

procedure TWatchdog.Execute;
var
  Data: TBytes;
  No: Int64;
  Name, Options: string;
  Slow: Boolean;
begin
  while not Terminated do
  begin
    Sleep(500);
    Slow := False;
    Lock.Enter;
    try
      if (CaseStart <> 0) and not CaseSaved and (Ticks - CaseStart > HangMs) then
      begin
        CaseSaved := True;
        Slow := True;
        Data := CaseData;
        No := CaseNo;
        Name := CaseFile;
        Options := CaseOptions;
      end;
    finally
      Lock.Leave;
    end;
    if Slow then
      SaveFinding(No, Name, Options, Data, Format('slower than %d s (hang?)', [HangMs div 1000]));
  end;
end;

{ ---- main -------------------------------------------------------------------- }

procedure Usage;
begin
  Writeln('JpxFuzz (jpx-pascal ', JpxVersion, ')');
  Writeln('usage: JpxFuzz <corpus> [-seconds n] [-seed n] [-out dir] [-hang s]');
  Writeln('       JpxFuzz <corpus> -seed n -case n [-out dir]');
  Halt(2);
end;

var
  CorpusPath, Limit: string;
  Seconds, OneCase, No: Int64;
  I: Integer;
  T0, LastReport, Now64: Int64;
  Watchdog: TWatchdog;
begin
  CorpusPath := '';
  Seconds := 0;
  OneCase := -1;
  Seed := (Ticks xor Trunc(Now * 86400000)) and $7FFFFFFF;
  OutDir := 'fuzz-out';
  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '-seconds') and (I < ParamCount) then
    begin
      Inc(I);
      Seconds := StrToInt64(ParamStr(I));
    end
    else if (ParamStr(I) = '-seed') and (I < ParamCount) then
    begin
      Inc(I);
      Seed := StrToInt64(ParamStr(I));
    end
    else if (ParamStr(I) = '-case') and (I < ParamCount) then
    begin
      Inc(I);
      OneCase := StrToInt64(ParamStr(I));
    end
    else if (ParamStr(I) = '-out') and (I < ParamCount) then
    begin
      Inc(I);
      OutDir := ParamStr(I);
    end
    else if (ParamStr(I) = '-hang') and (I < ParamCount) then
    begin
      Inc(I);
      HangMs := StrToInt64(ParamStr(I)) * 1000;
    end
    else if (CorpusPath = '') and (Copy(ParamStr(I), 1, 1) <> '-') then
      CorpusPath := ParamStr(I)
    else
      Usage;
    Inc(I);
  end;
  if CorpusPath = '' then
    Usage;

  LoadCorpus(CorpusPath);
  if Length(Corpus) = 0 then
  begin
    Writeln('no JPEG 2000 files in ', CorpusPath);
    Halt(2);
  end;

  Lock := TCriticalSection.Create;
  Watchdog := TWatchdog.Create(False);
  try
    if OneCase >= 0 then
      RunCase(OneCase, True)
    else
    begin
      if Seconds > 0 then
        Limit := IntToStr(Seconds) + ' s'
      else
        Limit := 'until stopped';
      Writeln(Format('JpxFuzz %s: %d file(s), seed %d, %s', [JpxVersion, Length(Corpus), Seed,
        Limit]));
      T0 := Ticks;
      LastReport := T0;
      No := 0;
      repeat
        RunCase(No, False);
        Inc(No);
        Now64 := Ticks;
        if Now64 - LastReport >= 10000 then
        begin
          LastReport := Now64;
          Writeln(Format('%d s: %d cases (%.0f/s), %d finding(s)', [(Now64 - T0) div 1000, No,
            No * 1000 / (Now64 - T0), Findings]));
        end;
      until (Seconds > 0) and (Now64 - T0 >= Seconds * 1000);
      Writeln(Format('JpxFuzz seed %d: %d cases in %d s, %d finding(s)', [Seed, No,
        (Ticks - T0) div 1000, Findings]));
    end;
  finally
    Watchdog.Terminate;
    Watchdog.WaitFor;
    Watchdog.Free;
    Lock.Free;
  end;
  if Findings > 0 then
    Halt(1);
end.
