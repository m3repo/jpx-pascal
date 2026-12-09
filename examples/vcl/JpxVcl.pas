unit JpxVcl;

{ jpx-pascal example: a decoded JPEG 2000 image as a VCL TBitmap (pf24bit).

  Handles grey, RGB, sYCC and palette images (pclr/cmap) and the channel
  order of cdef. Components are scaled to 8 bit and up-sampled to the image
  grid (nearest neighbour).
  Further channels (alpha) are ignored; CMYK, Lab and ICC profiles are not
  converted - the first three components are shown as RGB. }

interface

uses
  System.SysUtils, Vcl.Graphics, Jpx.Types, Jpx.Boxes, Jpx.Decoder;

const
  { Larger images give nil instead of a bitmap. }
  JpxMaxBitmapPixels = 200 * 1000 * 1000;

{ aImage as a new bitmap; nil when there is nothing to show or the image is
  larger than JpxMaxBitmapPixels. }
function JpxImageToBitmap(const aImage: TJpxImage): TBitmap;

{ Decodes aData and converts the result; nil when JpxDecode returns no image
  (aImage.Status and aImage.Messages say why). }
function JpxDecodeBitmap(const aData: TBytes; const aOptions: TJpxOptions;
  out aImage: TJpxImage): TBitmap;

implementation

type
  TChannel = record
    Plane: Integer;
    Column: Integer;          // palette column, -1 = the sample itself
    Lut: TBytes;              // palette column scaled to 8 bit
    XMap: TArray<Integer>;    // plane column for every image column
  end;

function Scale8(aValue: Int64; aBits: Integer; aSigned: Boolean): Byte;
begin
  if aBits < 1 then
    Exit(0);
  if aSigned then
    aValue := aValue + (Int64(1) shl (aBits - 1));
  if aBits > 8 then
    aValue := aValue div (Int64(1) shl (aBits - 8))
  else if aBits < 8 then
    aValue := aValue * 255 div ((Int64(1) shl aBits) - 1);
  if aValue < 0 then
    Result := 0
  else if aValue > 255 then
    Result := 255
  else
    Result := aValue;
end;

function Clamp8(aValue: Double): Byte;
begin
  if aValue <= 0 then
    Result := 0
  else if aValue >= 255 then
    Result := 255
  else
    Result := Round(aValue);
end;

function JpxImageToBitmap(const aImage: TJpxImage): TBitmap;
var
  Ch: array[0..2] of TChannel;
  RowStart: array[0..2] of Integer;
  Order: array[0..2] of Integer;
  Rgb: array[0..2] of Byte;
  Info: TJpxFileInfo;
  Count, Available, I, N, E, X, Y, V, W, H: Integer;
  UsePalette, Sycc: Boolean;
  Plane: ^TJpxPlane;
  Row: PByte;
  Cb, Cr: Double;
begin
  Result := nil;
  W := aImage.Width;
  H := aImage.Height;
  if (W <= 0) or (H <= 0) or (Int64(W) * H > JpxMaxBitmapPixels) then
    Exit;
  Info := aImage.FileInfo;

  // Channels: from the channel map when there is a palette, otherwise the
  // first components; one channel = grey, three = colour.
  UsePalette := (Info.Palette.Entries > 0) and (Length(Info.ChannelMap) > 0);
  if UsePalette then
    Available := Length(Info.ChannelMap)
  else
    Available := Length(aImage.Planes);
  Count := Available;
  if Count >= 3 then
    Count := 3
  else if Count >= 1 then
    Count := 1
  else
    Exit;
  // cdef can put the colours in another order (colour n = association n)
  for I := 0 to Count - 1 do
    Order[I] := I;
  for I := 0 to High(Info.ChannelDefs) do
    if (Info.ChannelDefs[I].Typ = JpxChannelColor) and
      (Info.ChannelDefs[I].Assoc >= 1) and (Info.ChannelDefs[I].Assoc <= Count) then
      Order[Info.ChannelDefs[I].Assoc - 1] := Info.ChannelDefs[I].Channel;
  for I := 0 to Count - 1 do
  begin
    N := Order[I];
    if (N < 0) or (N >= Available) then
      Exit;
    Ch[I].Plane := N;
    Ch[I].Column := -1;
    if UsePalette then
    begin
      Ch[I].Plane := Info.ChannelMap[N].Component;
      if Info.ChannelMap[N].MapType = 1 then
        Ch[I].Column := Info.ChannelMap[N].Column;
    end;
    if (Ch[I].Plane < 0) or (Ch[I].Plane >= Length(aImage.Planes)) or
      (Ch[I].Column >= Info.Palette.Columns) then
      Exit;
    Plane := @aImage.Planes[Ch[I].Plane];
    if (Plane.Width <= 0) or (Plane.Height <= 0) or
      (Length(Plane.Data) < Int64(Plane.Width) * Plane.Height) then
      Exit;
    if Ch[I].Column >= 0 then
    begin
      SetLength(Ch[I].Lut, Info.Palette.Entries);
      for E := 0 to Info.Palette.Entries - 1 do
        Ch[I].Lut[E] := Scale8(Info.Palette.Values[E * Info.Palette.Columns + Ch[I].Column],
          Info.Palette.Precision[Ch[I].Column], Info.Palette.Signed[Ch[I].Column]);
    end;
    SetLength(Ch[I].XMap, W);
    for X := 0 to W - 1 do
      Ch[I].XMap[X] := Int64(X) * Plane.Width div W;
  end;
  Sycc := (Count = 3) and not UsePalette and not aImage.Mct and
    (Info.ColorMethod = 1) and (Info.EnumCs = JpxCsSYCC);

  Result := TBitmap.Create;
  try
    Result.PixelFormat := pf24bit;
    Result.SetSize(W, H);
    for Y := 0 to H - 1 do
    begin
      for I := 0 to Count - 1 do
      begin
        Plane := @aImage.Planes[Ch[I].Plane];
        RowStart[I] := (Int64(Y) * Plane.Height div H) * Plane.Width;
      end;
      Row := Result.ScanLine[Y];
      for X := 0 to W - 1 do
      begin
        for I := 0 to Count - 1 do
        begin
          Plane := @aImage.Planes[Ch[I].Plane];
          V := Plane.Data[RowStart[I] + Ch[I].XMap[X]];
          if Ch[I].Column < 0 then
            Rgb[I] := Scale8(V, Plane.Precision, Plane.Signed)
          else if V < 0 then
            Rgb[I] := Ch[I].Lut[0]
          else if V > High(Ch[I].Lut) then
            Rgb[I] := Ch[I].Lut[High(Ch[I].Lut)]
          else
            Rgb[I] := Ch[I].Lut[V];
        end;
        if Count = 1 then
        begin
          Row[0] := Rgb[0];
          Row[1] := Rgb[0];
          Row[2] := Rgb[0];
        end
        else
        begin
          if Sycc then
          begin
            Cb := Rgb[1] - 128;
            Cr := Rgb[2] - 128;
            V := Rgb[0];
            Rgb[0] := Clamp8(V + 1.402 * Cr);
            Rgb[1] := Clamp8(V - 0.344136 * Cb - 0.714136 * Cr);
            Rgb[2] := Clamp8(V + 1.772 * Cb);
          end;
          // Windows bitmaps are BGR
          Row[0] := Rgb[2];
          Row[1] := Rgb[1];
          Row[2] := Rgb[0];
        end;
        Inc(Row, 3);
      end;
    end;
  except
    FreeAndNil(Result);
    raise;
  end;
end;

function JpxDecodeBitmap(const aData: TBytes; const aOptions: TJpxOptions;
  out aImage: TJpxImage): TBitmap;
begin
  Result := nil;
  if JpxDecode(aData, aOptions, aImage) then
    Result := JpxImageToBitmap(aImage);
end;

end.
