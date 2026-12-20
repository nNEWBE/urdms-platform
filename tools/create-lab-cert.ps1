<#
.SYNOPSIS
Creates a free, local self-signed Authenticode Code Signing certificate for your lab PCs.
Exports ONLY the public certificate (tools\URDMS-Lab-CA.cer) to trust on lab PCs via tools\trust-lab-cert.cmd.
The private key stays safely in your Windows user certificate store (Cert:\CurrentUser\My).
#>
param(
  [string]$PublisherName = "URDMS Lab Publisher",
  [string]$OutCer = (Join-Path $PSScriptRoot "URDMS-Lab-CA.cer")
)

$ErrorActionPreference = "Stop"

$existing = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.Subject -eq "CN=$PublisherName" } | Sort-Object NotAfter -Descending | Select-Object -First 1
if ($existing -and $existing.NotAfter -gt (Get-Date).AddMonths(6)) {
  $cert = $existing
  Write-Host "Reusing existing lab signing certificate: $($cert.Subject)" -ForegroundColor Cyan
} else {
  $cert = New-SelfSignedCertificate `
    -Type CodeSigningCert `
    -Subject "CN=$PublisherName" `
    -FriendlyName $PublisherName `
    -KeyAlgorithm RSA `
    -KeyLength 3072 `
    -HashAlgorithm SHA256 `
    -CertStoreLocation "Cert:\CurrentUser\My" `
    -NotAfter (Get-Date).AddYears(10)
  Write-Host "Created new 10-year lab code-signing certificate: $($cert.Subject)" -ForegroundColor Green
}

Export-Certificate -Cert $cert -FilePath $OutCer -Force | Out-Null

Write-Host ""
Write-Host "Public certificate exported to: $OutCer" -ForegroundColor Green
Write-Host "Thumbprint (URDMS_SIGN_SHA1):   $($cert.Thumbprint)" -ForegroundColor Yellow
Write-Host ""
Write-Host "Next steps (100% free for your lab PCs):"
Write-Host "  1. To build a signed installer on this PC, run:"
Write-Host "       `$env:URDMS_SIGN_SHA1 = '$($cert.Thumbprint)'"
Write-Host "       cmd /c controller-app\installer\build-installer.cmd"
Write-Host "  2. Copy tools\URDMS-Lab-CA.cer and tools\trust-lab-cert.cmd to each lab PC"
Write-Host "     and run trust-lab-cert.cmd once as Administrator (or deploy the .cer via GPO)."
Write-Host "     After that, signed URDMS-Setup.exe installs show '$PublisherName' with no SmartScreen warning."
