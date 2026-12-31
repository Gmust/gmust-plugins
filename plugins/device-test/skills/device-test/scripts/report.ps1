# Windows counterpart of report.mjs (the script itself is cross-platform Node). UNTESTED ON WINDOWS: see README.md.
node (Join-Path $PSScriptRoot "report.mjs") @args
exit $LASTEXITCODE
