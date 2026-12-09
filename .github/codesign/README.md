# Windows code signing (Certum SimplySign, in the release workflow)

The release signs the Windows executables (x64 and arm64) with VI Translator's Certum "Open Source
Code Signing in the cloud" certificate, before the update signatures (.sig) are made over them. The
key stays in Certum's cloud; a Windows runner logs in to it with SimplySign Desktop and a one-time
code made from the SimplySign token's secret, signs with signtool (SHA-256, timestamped by
time.certum.pl), checks each signature, and logs out.

The scripts are from [TIANLI0/codesign](https://github.com/TIANLI0/codesign) (MIT), kept here so no
outside action ever sees the secrets. SimplySign Desktop is pinned (version and SHA-256 in
Install-SimplySign.ps1) and its installer's Asseco/Certum signature is checked before it runs.

## Secrets (GitHub environment `codesign`, usable from `v*` tags only)

- `CERTUM_EMAIL`: the SimplySign account's e-mail.
- `CERTUM_OTPAUTH`: the whole `otpauth://totp/...` line of the SimplySign token's activation QR code.
  Together with the e-mail it signs as VI Translator: never put it anywhere else; if it leaks,
  register the SimplySign token again (a new QR code, so a new secret) and replace it here.
- Variable `CERTUM_THUMBPRINT`: the certificate's SHA-1 thumbprint, so no other certificate is used.
  A renewed certificate has a new one: update it then.
