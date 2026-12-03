# Security

jpx-pascal is meant for files from untrusted sources: viewers, PDF readers,
converters, upload handling. A file that makes the decoder crash, hang,
read or write outside its buffers, overflow, or allocate far beyond the
limits in `TJpxOptions` is a security problem.

## Reporting

Please **do not open a public issue** for such a problem. Report it
privately through GitHub: *Security* tab of the repository, then
*Report a vulnerability*.

Helpful in a report:

- the file (or a way to make it) and what happens: exception, access
  violation, hang, memory use
- compiler and platform (Delphi version, Win32/Win64, or FPC version and
  OS), and the options used (`TJpxOptions`)
- the output of `jpxinfo <file>` if it gets that far

You will get an answer within a week. Fixes are released as a new version;
the report is credited unless you prefer otherwise.

## Supported versions

Only the latest release gets security fixes.
