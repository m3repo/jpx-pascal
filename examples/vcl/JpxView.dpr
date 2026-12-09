program JpxView;

{ jpx-pascal example: shows a JPEG 2000 file in a VCL window.

    JpxView [file]

  The conversion to a TBitmap is in JpxVcl.pas and can be used on its own. }

uses
  Vcl.Forms,
  Jpx.Types in '..\..\src\Jpx.Types.pas',
  Jpx.Codestream in '..\..\src\Jpx.Codestream.pas',
  Jpx.Boxes in '..\..\src\Jpx.Boxes.pas',
  Jpx.Mq in '..\..\src\Jpx.Mq.pas',
  Jpx.Tier1 in '..\..\src\Jpx.Tier1.pas',
  Jpx.Tier2 in '..\..\src\Jpx.Tier2.pas',
  Jpx.Transform in '..\..\src\Jpx.Transform.pas',
  Jpx.Decoder in '..\..\src\Jpx.Decoder.pas',
  JpxVcl in 'JpxVcl.pas',
  JpxViewMain in 'JpxViewMain.pas';

{$R *.res}

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TJpxViewForm, JpxViewForm);
  if ParamCount > 0 then
    JpxViewForm.LoadFile(ParamStr(1));
  Application.Run;
end.
