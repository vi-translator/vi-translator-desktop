# From TIANLI0/codesign (MIT License, Copyright (c) 2026 TIANLI0), adapted for VI Translator's release.
# Ends the SimplySign cloud session (the job's last step, also when an earlier step failed).
$exe = $env:CODESIGN_SIMPLYSIGN_EXE
if ($exe -and (Test-Path -LiteralPath $exe)) {
    $p = Start-Process -FilePath $exe -ArgumentList '/close' -PassThru -ErrorAction SilentlyContinue
    if ($p) { [void]$p.WaitForExit(15000) }
    Start-Sleep -Seconds 3
    Get-Process SimplySignDesktop -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Write-Host 'SimplySign session closed.'
} else { Write-Host 'SimplySign was not started in this job.' }
