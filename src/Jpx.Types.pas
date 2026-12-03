unit Jpx.Types;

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

  Shared types: status, error, messages, bounds-checked byte reader and the
  structure description (offset, length, name, value, text, parent) that the
  box and marker readers emit while parsing.

  Depends on the RTL only. }

{$I jpx.inc}

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF};

type
  { Raised inside the decoder only; the public functions catch it and turn it
    into a status plus a message. Offset = position in the input, -1 = none. }
  EJpxError = class(Exception)
  public
    Offset: Int64;
    constructor CreateAt(aOffset: Int64; const aMsg: string);
  end;

  TJpxStatus = (
    jsOk,            // everything decoded
    jsPartial,       // damaged or truncated data: what could be decoded is there
    jsCancelled,     // the cancel hook asked to stop
    jsUnsupported,   // a feature this decoder does not implement
    jsLimit,         // a size or memory limit was hit
    jsError);        // nothing usable

  { Same signature as a typical render cancel hook: set aCancel to True to stop. }
  TJpxCancelEvent = procedure(var aCancel: Boolean) of object;

  TJpxStructureDepth = (
    sdNone,          // no structure
    sdMarkers,       // boxes, markers with their fields, tile-parts
    sdPackets);      // additionally the packets of each tile (needs tier 2)

  TJpxStructKind = (
    jskFile,         // the whole input
    jskBox,          // a JP2 box
    jskSuperBox,     // a JP2 box that contains boxes
    jskMarker,       // a codestream marker without parameters (SOC, SOD, EOC)
    jskSegment,      // a codestream marker segment
    jskField,        // a field inside a box or segment
    jskTable,        // a repeated group inside a box or segment
    jskData,         // payload that is not described further (packet data)
    jskError);       // where reading stopped

  TJpxStructNode = record
    Offset: Int64;   // relative to the start of the input
    Length: Int64;
    Parent: Integer; // index into the node array, -1 = top level
    Kind: TJpxStructKind;
    Name: string;    // 'SIZ', 'ihdr', 'Xsiz'
    Value: string;   // short: '2368 x 3202, 1 component, 8 bit'
    Text: string;    // one sentence that explains the part
  end;

  TJpxStructNodes = TArray<TJpxStructNode>;

  { Collects structure nodes. When disabled or full, Add returns
    CJpxNoNode and children of such a node are dropped as well. }
  TJpxStructBuilder = class
  private
    FNodes: TJpxStructNodes;
    FCount: Integer;
    FEnabled: Boolean;
    FMaxNodes: Integer;
    FTruncated: Boolean;
  public
    constructor Create(aEnabled: Boolean; aMaxNodes: Integer = 20000);
    function Add(aParent: Integer; aOffset, aLength: Int64; aKind: TJpxStructKind;
      const aName, aValue, aText: string): Integer;
    procedure SetLength(aNode: Integer; aLength: Int64);
    procedure SetValue(aNode: Integer; const aValue: string);
    function ToArray: TJpxStructNodes;
    property Count: Integer read FCount;
    property Enabled: Boolean read FEnabled;
    property Truncated: Boolean read FTruncated;
  end;

  { Findings in reading order. }
  TJpxMessages = record
    Items: TArray<string>;
    procedure Add(aOffset: Int64; const aText: string);
    function Count: Integer;
  end;

  { Big-endian reads with bounds checks against the window [Start, Stop). }
  TJpxReader = record
    Data: TBytes;
    Start, Stop: Int64;
    procedure Init(const aData: TBytes; aStart, aStop: Int64);
    procedure Need(aPos, aCount: Int64);
    function Has(aPos, aCount: Int64): Boolean;
    function U8(aPos: Int64): Byte;
    function U16(aPos: Int64): Word;
    function U32(aPos: Int64): Cardinal;
    function U64(aPos: Int64): UInt64;
  end;

const
  CJpxNoNode = -2;        // returned by TJpxStructBuilder.Add when nothing was added
  CJpxMaxComponents = 16384;

{ Four-character code as text, non-printable bytes as \xx. }
function JpxFourCC(aValue: Cardinal): string;

function JpxStatusName(aStatus: TJpxStatus): string;

implementation

{ EJpxError }

constructor EJpxError.CreateAt(aOffset: Int64; const aMsg: string);
begin
  inherited Create(aMsg);
  Offset := aOffset;
end;

{ TJpxStructBuilder }

constructor TJpxStructBuilder.Create(aEnabled: Boolean; aMaxNodes: Integer);
begin
  inherited Create;
  FEnabled := aEnabled;
  FMaxNodes := aMaxNodes;
end;

function TJpxStructBuilder.Add(aParent: Integer; aOffset, aLength: Int64;
  aKind: TJpxStructKind; const aName, aValue, aText: string): Integer;
begin
  Result := CJpxNoNode;
  if not FEnabled or (aParent = CJpxNoNode) then
    Exit;
  if FCount >= FMaxNodes then
  begin
    FTruncated := True;
    Exit;
  end;
  if FCount = Length(FNodes) then
    System.SetLength(FNodes, FCount * 2 + 64);
  FNodes[FCount].Offset := aOffset;
  FNodes[FCount].Length := aLength;
  FNodes[FCount].Parent := aParent;
  FNodes[FCount].Kind := aKind;
  FNodes[FCount].Name := aName;
  FNodes[FCount].Value := aValue;
  FNodes[FCount].Text := aText;
  Result := FCount;
  Inc(FCount);
end;

procedure TJpxStructBuilder.SetLength(aNode: Integer; aLength: Int64);
begin
  if (aNode >= 0) and (aNode < FCount) then
    FNodes[aNode].Length := aLength;
end;

procedure TJpxStructBuilder.SetValue(aNode: Integer; const aValue: string);
begin
  if (aNode >= 0) and (aNode < FCount) then
    FNodes[aNode].Value := aValue;
end;

function TJpxStructBuilder.ToArray: TJpxStructNodes;
begin
  Result := Copy(FNodes, 0, FCount);
end;

{ TJpxMessages }

procedure TJpxMessages.Add(aOffset: Int64; const aText: string);
var
  N: Integer;
begin
  N := Length(Items);
  System.SetLength(Items, N + 1);
  if aOffset >= 0 then
    Items[N] := Format('at %d: %s', [aOffset, aText])
  else
    Items[N] := aText;
end;

function TJpxMessages.Count: Integer;
begin
  Result := Length(Items);
end;

{ TJpxReader }

resourcestring
  SJpxUnexpectedEnd = 'unexpected end of data (%d bytes needed)';

procedure TJpxReader.Init(const aData: TBytes; aStart, aStop: Int64);
begin
  Data := aData;
  if aStart < 0 then
    aStart := 0;
  if aStop > Length(aData) then
    aStop := Length(aData);
  Start := aStart;
  Stop := aStop;
end;

function TJpxReader.Has(aPos, aCount: Int64): Boolean;
begin
  Result := (aPos >= Start) and (aCount >= 0) and (aPos + aCount <= Stop);
end;

procedure TJpxReader.Need(aPos, aCount: Int64);
begin
  if not Has(aPos, aCount) then
    raise EJpxError.CreateAt(aPos, Format(SJpxUnexpectedEnd, [aCount]));
end;

function TJpxReader.U8(aPos: Int64): Byte;
begin
  Need(aPos, 1);
  Result := Data[aPos];
end;

function TJpxReader.U16(aPos: Int64): Word;
begin
  Need(aPos, 2);
  Result := (Word(Data[aPos]) shl 8) or Data[aPos + 1];
end;

function TJpxReader.U32(aPos: Int64): Cardinal;
begin
  Need(aPos, 4);
  Result := (Cardinal(Data[aPos]) shl 24) or (Cardinal(Data[aPos + 1]) shl 16) or
    (Cardinal(Data[aPos + 2]) shl 8) or Data[aPos + 3];
end;

function TJpxReader.U64(aPos: Int64): UInt64;
begin
  Result := (UInt64(U32(aPos)) shl 32) or U32(aPos + 4);
end;

function JpxFourCC(aValue: Cardinal): string;
var
  I: Integer;
  B: Byte;
begin
  Result := '';
  for I := 3 downto 0 do
  begin
    B := Byte(aValue shr (I * 8));
    if (B >= 32) and (B < 127) then
      Result := Result + Char(B)
    else
      Result := Result + '\' + IntToHex(B, 2);
  end;
end;

function JpxStatusName(aStatus: TJpxStatus): string;
const
  Names: array[TJpxStatus] of string = ('ok', 'partial', 'cancelled', 'unsupported',
    'limit', 'error');
begin
  Result := Names[aStatus];
end;

end.
