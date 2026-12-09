unit JpxViewMain;

{ jpx-pascal example: main form of JpxView. Built in code, there is no .dfm. }

interface

uses
  System.SysUtils, System.Classes, System.IOUtils, System.Diagnostics,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.StdCtrls, Vcl.ExtCtrls,
  Vcl.ComCtrls, Vcl.Dialogs, Jpx.Types, Jpx.Decoder, JpxVcl;

type
  TJpxViewForm = class(TForm)
  private
    FToolbar: TPanel;
    FOpen: TButton;
    FFit: TCheckBox;
    FBox: TScrollBox;
    FImage: TImage;
    FMessages: TMemo;
    FStatus: TStatusBar;
    FDialog: TOpenDialog;
    procedure OpenClick(Sender: TObject);
    procedure FitClick(Sender: TObject);
  public
    constructor Create(aOwner: TComponent); override;
    procedure LoadFile(const aFileName: string);
  end;

var
  JpxViewForm: TJpxViewForm;

implementation

constructor TJpxViewForm.Create(aOwner: TComponent);
begin
  inherited CreateNew(aOwner);
  Caption := 'JpxView';
  Width := 1000;
  Height := 750;
  Position := poScreenCenter;

  FToolbar := TPanel.Create(Self);
  FToolbar.Parent := Self;
  FToolbar.Align := alTop;
  FToolbar.Height := 36;
  FToolbar.BevelOuter := bvNone;

  FOpen := TButton.Create(Self);
  FOpen.Parent := FToolbar;
  FOpen.SetBounds(6, 6, 90, 25);
  FOpen.Caption := 'Open...';
  FOpen.OnClick := OpenClick;

  FFit := TCheckBox.Create(Self);
  FFit.Parent := FToolbar;
  FFit.SetBounds(110, 10, 120, 17);
  FFit.Caption := 'Fit to window';
  FFit.Checked := True;
  FFit.OnClick := FitClick;

  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.SimplePanel := True;

  FMessages := TMemo.Create(Self);
  FMessages.Parent := Self;
  FMessages.Align := alBottom;
  FMessages.Height := 80;
  FMessages.ReadOnly := True;
  FMessages.ScrollBars := ssVertical;
  FMessages.Visible := False;

  FBox := TScrollBox.Create(Self);
  FBox.Parent := Self;
  FBox.Align := alClient;
  FBox.Color := clAppWorkSpace;
  FBox.ParentColor := False;

  FImage := TImage.Create(Self);
  FImage.Parent := FBox;

  FDialog := TOpenDialog.Create(Self);
  FDialog.Filter := 'JPEG 2000 (*.jp2;*.jpx;*.jpf;*.j2k;*.j2c;*.jpc)|' +
    '*.jp2;*.jpx;*.jpf;*.j2k;*.j2c;*.jpc|All files (*.*)|*.*';

  FitClick(nil);
end;

procedure TJpxViewForm.OpenClick(Sender: TObject);
begin
  if FDialog.Execute then
    LoadFile(FDialog.FileName);
end;

procedure TJpxViewForm.FitClick(Sender: TObject);
begin
  if FFit.Checked then
  begin
    FImage.AutoSize := False;
    FImage.Align := alClient;
    FImage.Stretch := True;
    FImage.Proportional := True;
    FImage.Center := True;
  end
  else
  begin
    FImage.Align := alNone;
    FImage.Stretch := False;
    FImage.Center := False;
    FImage.SetBounds(0, 0, FImage.Width, FImage.Height);
    FImage.AutoSize := True;
  end;
end;

procedure TJpxViewForm.LoadFile(const aFileName: string);
var
  Data: TBytes;
  Img: TJpxImage;
  Bmp: TBitmap;
  Watch: TStopwatch;
  Shown: Boolean;
  S: string;
begin
  Data := TFile.ReadAllBytes(aFileName);
  Watch := TStopwatch.StartNew;
  Bmp := JpxDecodeBitmap(Data, TJpxOptions.Default, Img);
  Watch.Stop;
  Shown := Bmp <> nil;
  try
    FImage.Picture.Assign(Bmp);
  finally
    Bmp.Free;
  end;
  FitClick(nil);

  Caption := 'JpxView - ' + ExtractFileName(aFileName);
  S := Format('%d x %d, %d component(s), %s, %d ms',
    [Img.Width, Img.Height, Length(Img.Planes), JpxStatusName(Img.Status),
     Watch.ElapsedMilliseconds]);
  if Img.Reduced > 0 then
    S := S + Format(', %d level(s) dropped', [Img.Reduced]);
  if not Shown and (Img.Status in [jsOk, jsPartial]) then
    S := S + ', too large to show';
  FStatus.SimpleText := S;
  FMessages.Lines.Text := string.Join(sLineBreak, Img.Messages);
  FMessages.Visible := Length(Img.Messages) > 0;
  FMessages.Top := FStatus.Top - FMessages.Height;   // above the status bar
end;

end.
