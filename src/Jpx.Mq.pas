unit Jpx.Mq;

{ ProDelphi: this unit is not measured. Its inner loops are too fine-grained -
  the instrumentation would cost more than the code and switches off
  optimization and inlining for the whole unit. }
{$IF DEFINED(PROFILE)}{$UNDEF PROFILE}{$OPTIMIZATION ON}{$INLINE ON}{$IFEND}

{ jpx-pascal - a JPEG 2000 decoder in Object Pascal (Delphi and Free Pascal).

  Copyright 2026 Martin Niedergesäß
  Portions derived from pdf.js, src/core/arithmetic_decoder.js (tag v4.1.392,
  commit fcb76a78ddbbbb3b23d95b5866f0af3ccf834c7e), Copyright 2012 Mozilla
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

  MQ arithmetic decoder (ISO/IEC 15444-1 Annex C; the same coder as in
  JBIG2, ISO/IEC 14492 Annex E) and the raw bit reader of the bypass mode
  (D.6). Follows the software conventions of C.3: 32-bit C register, A, CT.
  Reading past the end of the segment behaves as if 0xFF bytes followed
  (a marker), as the standard requires.

  A context is one byte: (state index shl 1) or MPS.

  Overflow checking is off in this unit on purpose: the C register is a
  32-bit register whose carries out of bit 31 are discarded by definition
  (C.3); range checking stays on. }

{$I jpx.inc}
{$OVERFLOWCHECKS OFF}

interface

type
  TJpxMqDecoder = record
  private
    FData: PByte;
    FPos, FEnd: Integer;
    FC: Cardinal;
    FA: Cardinal;
    FCT: Integer;
    procedure ByteIn;
    function ByteAt(aPos: Integer): Byte; inline;
    function Exchange(var aContext: Byte; aQe: Cardinal; aLps: Boolean): Integer;
  public
    { Starts decoding aLength bytes at aData. aData may be nil when aLength = 0. }
    procedure Init(aData: PByte; aLength: Integer);
    { One decision. The common case (MPS without renormalization) is inline,
      the rest goes to Exchange. }
    function Decode(var aContext: Byte): Integer; inline;
    { Raw (bypass) mode: plain bits with bit stuffing after 0xFF. }
    procedure RawInit(aData: PByte; aLength: Integer);
    function RawDecode: Integer;
  end;

var
  { Qe by context byte ((state shl 1) or MPS). In the interface only because
    the inline Decode reads it. }
  JpxMqQe: array[0..93] of Cardinal;

implementation

const
  // Table C.2: Qe, next index after MPS / LPS, switch flag
  QeValue: array[0..46] of Cardinal = (
    $5601, $3401, $1801, $0AC1, $0521, $0221, $5601, $5401, $4801, $3801,
    $3001, $2401, $1C01, $1601, $5601, $5401, $5101, $4801, $3801, $3401,
    $3001, $2801, $2401, $2201, $1C01, $1801, $1601, $1401, $1201, $1101,
    $0AC1, $09C1, $08A1, $0521, $0441, $02A1, $0221, $0141, $0111, $0085,
    $0049, $0025, $0015, $0009, $0005, $0001, $5601);
  QeNmps: array[0..46] of Byte = (
    1, 2, 3, 4, 5, 38, 7, 8, 9, 10, 11, 12, 13, 29, 15, 16, 17, 18, 19, 20,
    21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38,
    39, 40, 41, 42, 43, 44, 45, 45, 46);
  QeNlps: array[0..46] of Byte = (
    1, 6, 9, 12, 29, 33, 6, 14, 14, 14, 17, 18, 20, 21, 14, 14, 15, 16, 17,
    18, 19, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 36, 37, 38, 39, 40, 41, 42, 43, 46);
  QeSwitch: array[0..46] of Byte = (
    1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);

var
  // next context byte after an MPS / LPS decision (Table C.2 with the switch)
  MqNextMps, MqNextLps: array[0..93] of Byte;

procedure InitTables;
var
  I, Mps: Integer;
begin
  for I := 0 to 46 do
    for Mps := 0 to 1 do
    begin
      JpxMqQe[I * 2 + Mps] := QeValue[I];
      MqNextMps[I * 2 + Mps] := (QeNmps[I] shl 1) or Mps;
      MqNextLps[I * 2 + Mps] := (QeNlps[I] shl 1) or (Mps xor QeSwitch[I]);
    end;
end;

{ TJpxMqDecoder }

function TJpxMqDecoder.ByteAt(aPos: Integer): Byte;
begin
  if aPos < FEnd then
    Result := FData[aPos]
  else
    Result := $FF;
end;

procedure TJpxMqDecoder.ByteIn;
var
  B: Byte;
begin
  // C.3.4 (software convention)
  B := ByteAt(FPos);
  if B = $FF then
  begin
    if ByteAt(FPos + 1) > $8F then
    begin
      Inc(FC, $FF00);   // marker: feed 1-bits, do not advance
      FCT := 8;
    end
    else
    begin
      Inc(FPos);
      Inc(FC, Cardinal(ByteAt(FPos)) shl 9);
      FCT := 7;
    end;
  end
  else
  begin
    Inc(FPos);
    Inc(FC, Cardinal(ByteAt(FPos)) shl 8);
    FCT := 8;
  end;
end;

procedure TJpxMqDecoder.Init(aData: PByte; aLength: Integer);
begin
  // C.3.5 INITDEC
  FData := aData;
  FPos := 0;
  FEnd := aLength;
  FC := Cardinal(ByteAt(0)) shl 16;
  ByteIn;
  FC := FC shl 7;
  Dec(FCT, 7);
  FA := $8000;
end;

function TJpxMqDecoder.Decode(var aContext: Byte): Integer;
var
  Qe: Cardinal;
begin
  // C.3.2 DECODE: MPS path without renormalization here, the rest in Exchange
  Qe := JpxMqQe[aContext];
  FA := FA - Qe;
  if (FC shr 16) >= Qe then
  begin
    FC := FC - (Qe shl 16);
    if FA and $8000 <> 0 then
      Result := aContext and 1
    else
      Result := Exchange(aContext, Qe, False);
  end
  else
    Result := Exchange(aContext, Qe, True);
end;

function TJpxMqDecoder.Exchange(var aContext: Byte; aQe: Cardinal; aLps: Boolean): Integer;
var
  Lps: Boolean;
begin
  // LPS_EXCHANGE (aLps) or MPS_EXCHANGE, then C.3.3 RENORMD
  if aLps then
  begin
    Lps := FA >= aQe;
    FA := aQe;
  end
  else
    Lps := FA < aQe;
  if Lps then
  begin
    Result := 1 - (aContext and 1);
    aContext := MqNextLps[aContext];
  end
  else
  begin
    Result := aContext and 1;
    aContext := MqNextMps[aContext];
  end;
  repeat
    if FCT = 0 then
      ByteIn;
    FA := FA shl 1;
    FC := FC shl 1;
    Dec(FCT);
  until FA and $8000 <> 0;
end;

procedure TJpxMqDecoder.RawInit(aData: PByte; aLength: Integer);
begin
  FData := aData;
  FPos := 0;
  FEnd := aLength;
  FC := 0;
  FCT := 0;
end;

function TJpxMqDecoder.RawDecode: Integer;
begin
  if FCT = 0 then
  begin
    if FC = $FF then
    begin
      if ByteAt(FPos) > $8F then
      begin
        FC := $FF;
        FCT := 8;
      end
      else
      begin
        FC := ByteAt(FPos);
        Inc(FPos);
        FCT := 7;
      end;
    end
    else
    begin
      FC := ByteAt(FPos);
      Inc(FPos);
      FCT := 8;
    end;
  end;
  Dec(FCT);
  Result := (FC shr FCT) and 1;
end;

initialization
  InitTables;

end.
