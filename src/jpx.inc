// Compiler switches shared by all units of jpx-pascal.
//
// Free Pascal: Delphi mode with string = UnicodeString, as in Delphi.
// Delphi: no extended RTTI for the types declared here (they are never read
// through System.Rtti) and weak RTTI links, which keeps executables smaller.
// Define JPX_KEEP_RTTI to get Delphi's default RTTI back.

{$IFDEF FPC}
  {$MODE DELPHIUNICODE}
  {$H+}
  {$CODEPAGE UTF8}
{$ELSE}
  {$IFNDEF JPX_KEEP_RTTI}
    {$RTTI EXPLICIT METHODS([]) PROPERTIES([]) FIELDS([])}
    {$WEAKLINKRTTI ON}
  {$ENDIF}
{$ENDIF}
