# From TIANLI0/codesign (MIT License, Copyright (c) 2026 TIANLI0), adapted for VI Translator's release.
# Signs in to SimplySign Desktop with a TOTP generated from the otpauth:// URI and waits until the Certum
# code-signing certificate is usable from CurrentUser\My. Secrets come from the environment only:
#   CODESIGN_EMAIL     SimplySign account e-mail
#   CODESIGN_OTPAUTH   the full otpauth://totp/... URI of the activation QR code
#   CODESIGN_THUMBPRINT_EXPECTED (optional) SHA-1 thumbprint the certificate must have
# Nothing secret is printed: on GitHub Actions the secret and every generated code are masked in the log before use,
# and outside Actions (a local test) the mask commands are not written at all, since they would print the values.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'Totp.ps1')

$trim = [char[]]@([char]0xFEFF, ' ', "`t", "`r", "`n", '"', "'")
$email = "$env:CODESIGN_EMAIL".Trim($trim)
$otpUri = "$env:CODESIGN_OTPAUTH".Trim($trim)
$expected = ("$env:CODESIGN_THUMBPRINT_EXPECTED" -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
$exe = if ($env:CODESIGN_SIMPLYSIGN_EXE) { $env:CODESIGN_SIMPLYSIGN_EXE } else { Join-Path $env:ProgramFiles 'Certum\SimplySign Desktop\SimplySignDesktop.exe' }

if (-not $email -or -not $otpUri) {
    throw 'CERTUM_EMAIL / CERTUM_OTPAUTH are empty: the job needs "environment: codesign" and those secrets in it (.github/codesign/README.md).'
}
if ($expected -and $expected.Length -ne 40) { throw 'thumbprint must be 40 hexadecimal characters (SHA-1).' }
# ::add-mask:: hides a value in GitHub's log, but in a local console it prints the value: only emit it on Actions.
function Hide-Value([string]$Value) { if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::add-mask::$Value" } }

$otp = ConvertFrom-OtpAuthUri $otpUri
Hide-Value $otp.Secret
$key = ConvertFrom-Base32 $otp.Secret

function Get-Period { [long][Math]::Floor([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() / $otp.Period) }

# A fresh code early in its window, from a period after the last attempt (Certum rejects a second try in a
# period whose code was already refused, and validates a few seconds after submission).
$script:lastPeriod = -1L
function Get-FreshCode {
    while ($true) {
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $period = [long][Math]::Floor($now / $otp.Period)
        $left = $otp.Period - ($now % $otp.Period)
        if ($period -gt $script:lastPeriod -and $left -ge 20) { break }
        Start-Sleep -Seconds ($left + 1)
    }
    $script:lastPeriod = $period
    $code = Get-TotpCode -Key $key -Counter $period -Algorithm $otp.Algorithm -Digits $otp.Digits
    Hide-Value $code
    $code
}

function Get-CodeSigningCertificates {
    @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue | Where-Object {
            $_.HasPrivateKey -and ($_.EnhancedKeyUsageList | Where-Object { $_.ObjectId -eq '1.3.6.1.5.5.7.3.3' }) -and
            $_.NotBefore -le (Get-Date) -and $_.NotAfter -gt (Get-Date)
        })
}

function Find-SigningCertificate {
    $all = Get-CodeSigningCertificates
    if ($expected) { return @($all | Where-Object { $_.Thumbprint -eq $expected }) | Select-Object -First 1 }
    $certum = @($all | Where-Object { $_.Issuer -match 'Certum' })
    if ($certum.Count -gt 1) { throw "Several Certum code-signing certificates are available ($($certum.Thumbprint -join ', ')); set the CERTUM_THUMBPRINT variable." }
    $certum | Select-Object -First 1
}

function Wait-Certificate([int]$Seconds) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $c = Find-SigningCertificate
        if ($c) { return $c }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)
    $null
}

function Write-Windows {
    Add-Type -Namespace CodeSign -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, System.IntPtr p);
[DllImport("user32.dll")] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
public delegate bool EnumProc(System.IntPtr h, System.IntPtr p);
'@ -ErrorAction SilentlyContinue
    $ids = @(Get-Process SimplySignDesktop -ErrorAction SilentlyContinue | ForEach-Object Id)
    $found = [System.Collections.Generic.List[object]]::new()
    [CodeSign.Win+EnumProc]$cb = {
        param($h, $p)
        [uint32]$procId = 0
        [void][CodeSign.Win]::GetWindowThreadProcessId($h, [ref]$procId)
        if ($ids -contains $procId -and [CodeSign.Win]::IsWindowVisible($h)) {
            $sb = [Text.StringBuilder]::new(256); [void][CodeSign.Win]::GetWindowText($h, $sb, 256)
            $found.Add([pscustomobject]@{ Handle = $h; Title = $sb.ToString() })
        }
        $true
    }
    [void][CodeSign.Win]::EnumWindows($cb, [IntPtr]::Zero)
    Write-Host "SimplySign processes: $($ids.Count); visible windows: $(($found | ForEach-Object { "'$($_.Title)'" }) -join ', ')"
    $found
}

function Stop-SimplySign {
    & $exe /close 2>$null
    for ($i = 0; $i -lt 15 -and (Get-Process SimplySignDesktop -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Seconds 1 }
    Get-Process SimplySignDesktop -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 1
}

# SimplySign's own log says whether the login itself worked ("login ok" / "login failed(n)") and lists the
# certificates on the card. It holds no codes or tokens; the account e-mail is redacted before printing.
function Write-SimplySignLog {
    $file = Join-Path ([Environment]::GetFolderPath('MyDocuments')) ("SimplySignLog\SimplySign_{0}_log.txt" -f (Get-Date -Format 'yyyy_MM_dd'))
    if (-not (Test-Path $file)) { Write-Host "No SimplySign log at $file"; return }
    Write-Host '--- SimplySign log (last 60 lines, e-mail addresses redacted) ---'
    Get-Content $file -Tail 60 | ForEach-Object { $_ -replace '[^\s@]+@[^\s@]+', '<e-mail>' } | Write-Host
    Write-Host '--- end of SimplySign log ---'
}

$cert = $null
# 1) The client's own unattended login: SimplySignDesktop.exe /autologin <account> <token>.
for ($attempt = 1; $attempt -le 3 -and -not $cert; $attempt++) {
    # A second /autologin closes the running instance, which logs out and unregisters its certificates; close it
    # first and wait for it to exit so every attempt starts clean.
    if ($attempt -gt 1) { Stop-SimplySign }
    $code = Get-FreshCode
    Write-Host "Login attempt $attempt (/autologin)..."
    Start-Process -FilePath $exe -ArgumentList @('/autologin', $email, $code) | Out-Null
    $cert = Wait-Certificate 45
    if (-not $cert) { Write-Windows | Out-Null }
}

# 2) Fallback: fill in the login dialog (account, Tab, token, Enter) through the clipboard.
if (-not $cert) {
    Write-Host 'Falling back to the login dialog...'
    Stop-SimplySign
    New-ItemProperty -Path 'HKCU:\Software\Certum\SimplySign' -Name ShowLoginDialogOnStart -Value 1 -PropertyType DWord -Force | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    for ($attempt = 1; $attempt -le 2 -and -not $cert; $attempt++) {
        if (-not (Get-Process SimplySignDesktop -ErrorAction SilentlyContinue)) { Start-Process -FilePath $exe | Out-Null }
        $dialog = $null
        for ($i = 0; $i -lt 30 -and -not $dialog; $i++) {
            Start-Sleep -Seconds 1
            $dialog = Write-Windows | Where-Object { $_.Title -match 'SimplySign|Log ?in|Sign ?in' } | Select-Object -First 1
        }
        if (-not $dialog) { continue }
        $code = Get-FreshCode
        [void][CodeSign.Win]::SetForegroundWindow($dialog.Handle); Start-Sleep -Milliseconds 500
        Set-Clipboard -Value $email; $shell.SendKeys('^a'); $shell.SendKeys('{DEL}'); $shell.SendKeys('^v'); Start-Sleep -Milliseconds 300
        $shell.SendKeys('{TAB}'); Start-Sleep -Milliseconds 300
        Set-Clipboard -Value $code; $shell.SendKeys('^a'); $shell.SendKeys('{DEL}'); $shell.SendKeys('^v'); Start-Sleep -Milliseconds 300
        $shell.SendKeys('{ENTER}')
        Set-Clipboard -Value ' '
        $cert = Wait-Certificate 45
        if (-not $cert) {
            Write-Windows | Out-Null  # shows an error box's title before it is dismissed
            $shell.SendKeys('{ENTER}'); Start-Sleep -Seconds 2  # dismiss an error box, if any
        }
    }
}

if (-not $cert) {
    Write-SimplySignLog
    $present = @(Get-CodeSigningCertificates | Where-Object { $_.Issuer -match 'Certum' })
    if ($expected -and $present) {
        # Thumbprints are not secret; showing them makes a wrong CERTUM_THUMBPRINT obvious.
        throw "Logged in, but no certificate matches CERTUM_THUMBPRINT $expected. Certum code-signing certificates in CurrentUser\My: $($present.Thumbprint -join ', '). Update the CERTUM_THUMBPRINT variable."
    }
    throw 'SimplySign login failed: no Certum code-signing certificate appeared in CurrentUser\My. Check the e-mail/otpauth secrets and that the certificate is active (see the SimplySign log above).'
}

# The subject (the certificate holder's name) is not printed: workflow logs of public repositories are public.
Write-Host "Connected. Certificate issued by: $($cert.Issuer)"
Write-Host "  thumbprint: $($cert.Thumbprint)"
Write-Host "  valid to:   $($cert.NotAfter.ToString('yyyy-MM-dd'))"
if ($cert.NotAfter -lt (Get-Date).AddDays(30)) { Write-Host "::warning::The code-signing certificate expires on $($cert.NotAfter.ToString('yyyy-MM-dd')). Renew it at Certum." }

if ($env:GITHUB_ENV) {
    "CODESIGN_THUMBPRINT=$($cert.Thumbprint)" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
    "CODESIGN_TIMESTAMP_URL=http://time.certum.pl" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
    "CODESIGN_SIGN=$(Join-Path $PSScriptRoot 'Sign-Files.ps1')" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
}
if ($env:GITHUB_OUTPUT) { "thumbprint=$($cert.Thumbprint)" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8 }
