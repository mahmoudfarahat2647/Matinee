# setup_release_signing.ps1
# Interactive setup for Matinee's fixed Android release signing key.
# Compatible with Windows PowerShell 5.1 (built into Windows).
#
# What this script does:
#   1. Checks that keytool (JDK 17+) and GitHub CLI (gh) are ready.
#   2. Picks a keystore path outside this repository folder.
#   3. Creates a new PKCS12 signing key (or reuses an existing one).
#   4. Reads the public SHA-256 certificate fingerprint.
#   5. Uploads the key and passwords as GitHub Secrets and the fingerprint
#      as a GitHub Actions Variable (asking before overwriting existing ones).
#   6. Reminds you to back up the key and password privately and verify CI.
#
# Security:
#   - The keystore stays outside the repository folder.
#   - Passwords are entered hidden and never printed or passed on command lines.
#   - The keystore and passwords never enter git, logs, artifacts, or any chat.

$ErrorActionPreference = "Stop"

$SecretNames = @(
    "ANDROID_KEYSTORE_BASE64",
    "ANDROID_KEYSTORE_PASSWORD",
    "ANDROID_KEY_ALIAS",
    "ANDROID_KEY_PASSWORD"
)
$VariableName = "ANDROID_CERT_SHA256"

function Write-Step {
    param(
        [int]$Number,
        [int]$Total,
        [string]$Title
    )
    Write-Host ""
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host "Step $Number of ${Total}: $Title" -ForegroundColor Cyan
    Write-Host "==========================================================" -ForegroundColor Cyan
}

function Write-Next {
    param([string]$Message)
    Write-Host "Next: $Message" -ForegroundColor DarkGray
}

function ConvertFrom-SecureStringPlain {
    param([System.Security.SecureString]$Secure)
    $bstr = [IntPtr]::Zero
    try {
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        if ($bstr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
}

function Read-RequiredPassword {
    param(
        [string]$Prompt,
        [int]$MinLength = 6,
        [switch]$Confirm
    )
    while ($true) {
        $firstSecure = Read-Host -Prompt $Prompt -AsSecureString
        $first = ConvertFrom-SecureStringPlain -Secure $firstSecure
        if ([string]::IsNullOrEmpty($first) -or $first.Length -lt $MinLength) {
            $first = $null
            Write-Host "Password must be at least $MinLength characters. Please try again." -ForegroundColor Yellow
            continue
        }
        if (-not $Confirm) {
            return $first
        }
        $secondSecure = Read-Host -Prompt "Confirm password" -AsSecureString
        $second = ConvertFrom-SecureStringPlain -Secure $secondSecure
        if ($first -cne $second) {
            $first = $null
            $second = $null
            Write-Host "Passwords did not match. Please try again." -ForegroundColor Yellow
            continue
        }
        $second = $null
        return $first
    }
}

function Read-YesNo {
    param(
        [string]$Prompt,
        [bool]$DefaultYes = $false
    )
    $hint = if ($DefaultYes) { "[Y/n]" } else { "[y/N]" }
    while ($true) {
        $answer = (Read-Host -Prompt "$Prompt $hint").Trim().ToLowerInvariant()
        if ($answer -eq "") {
            return $DefaultYes
        }
        if ($answer -eq "y" -or $answer -eq "yes") {
            return $true
        }
        if ($answer -eq "n" -or $answer -eq "no") {
            return $false
        }
        Write-Host "Please enter y or n." -ForegroundColor Yellow
    }
}

function Find-KeytoolPath {
    $cmd = Get-Command "keytool.exe" -ErrorAction SilentlyContinue
    if (-not $cmd) {
        $cmd = Get-Command "keytool" -ErrorAction SilentlyContinue
    }
    if ($cmd) {
        return $cmd.Source
    }
    $candidates = @()
    if ($env:JAVA_HOME) {
        $candidates += (Join-Path $env:JAVA_HOME "bin\keytool.exe")
    }
    $candidates += "C:\Android\jdk-17\bin\keytool.exe"
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    return $null
}

function Get-RepositoryRoot {
    $gitCmd = Get-Command "git" -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $top = (& $gitCmd.Source rev-parse --show-toplevel 2>$null)
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($top)) {
            return [IO.Path]::GetFullPath($top.Trim())
        }
    }
    return [IO.Path]::GetFullPath($PSScriptRoot)
}

function Test-PathInsideDirectory {
    param(
        [string]$Path,
        [string]$Directory
    )
    $fullPath = [IO.Path]::GetFullPath($Path)
    $fullDir = [IO.Path]::GetFullPath($Directory).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $dirWithSep = $fullDir + [IO.Path]::DirectorySeparatorChar
    return ($fullPath.Equals($fullDir, [StringComparison]::OrdinalIgnoreCase) -or
            $fullPath.StartsWith($dirWithSep, [StringComparison]::OrdinalIgnoreCase))
}

function Escape-DnValue {
    param([string]$Value)
    return ($Value -replace '\\', '\\' -replace ',', '\,' -replace '"', '\"' -replace ';', '\;')
}

function Invoke-GhSecretSet {
    param(
        [string]$GhPath,
        [string]$Repo,
        [string]$Name,
        [string]$Value
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $GhPath
    $psi.Arguments = "secret set $Name --repo $Repo"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $writer = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
        try {
            $writer.Write($Value)
            $writer.Flush()
        } finally {
            $writer.Close()
        }
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()
        if ($proc.ExitCode -ne 0) {
            throw "Failed to set GitHub secret '$Name' (exit $($proc.ExitCode)). $stderr $stdout".Trim()
        }
    } finally {
        $proc.Dispose()
    }
}

$totalSteps = 6
$keystorePassword = $null
$keyPassword = $null
$keystoreBase64 = $null

try {
    # -------------------------------------------------------------------------
    # Step 1: Check prerequisites and target repository
    # -------------------------------------------------------------------------
    Write-Step -Number 1 -Total $totalSteps -Title "Check tools and GitHub sign-in"

    $keytoolPath = Find-KeytoolPath
    if (-not $keytoolPath) {
        throw "Could not find keytool.exe. Install JDK 17 (or run setup_android_minimal.ps1) and make sure JAVA_HOME or PATH is set."
    }
    Write-Host "Found keytool: $keytoolPath" -ForegroundColor Green

    $ghCmd = Get-Command "gh.exe" -ErrorAction SilentlyContinue
    if (-not $ghCmd) {
        $ghCmd = Get-Command "gh" -ErrorAction SilentlyContinue
    }
    if (-not $ghCmd) {
        throw "Could not find GitHub CLI (gh). Install it from https://cli.github.com/ and run 'gh auth login' first."
    }
    $ghPath = $ghCmd.Source
    Write-Host "Found gh: $ghPath" -ForegroundColor Green

    & $ghPath auth status | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "GitHub CLI is not signed in. Run 'gh auth login' and then run this script again."
    }
    Write-Host "GitHub CLI is signed in." -ForegroundColor Green

    $repoRoot = Get-RepositoryRoot
    $repoName = $null
    try {
        $repoJson = & $ghPath repo view --json nameWithOwner 2>$null
        if ($LASTEXITCODE -eq 0 -and $repoJson) {
            $repoText = ($repoJson -join "`n").Trim()
            if (-not [string]::IsNullOrWhiteSpace($repoText)) {
                $repoName = ($repoText | ConvertFrom-Json).nameWithOwner
            }
        }
    } catch {
        $repoName = $null
    }
    if ([string]::IsNullOrWhiteSpace($repoName)) {
        $repoName = (Read-Host -Prompt "Enter GitHub repository (owner/repo)").Trim()
    }
    if ($repoName -notmatch '^[^/\s]+/[^/\s]+$') {
        throw "Invalid repository name '$repoName'. Expected format: owner/repo."
    }
    Write-Host "Target repository: $repoName" -ForegroundColor Green
    Write-Host "Repository folder: $repoRoot" -ForegroundColor DarkGray
    Write-Next "Choose where to store the signing key file outside the repository folder."

    # -------------------------------------------------------------------------
    # Step 2: Choose keystore location outside the repository
    # -------------------------------------------------------------------------
    Write-Step -Number 2 -Total $totalSteps -Title "Choose keystore location"

    $defaultKeystorePath = Join-Path $env:USERPROFILE ".matinee-signing\matinee-release.jks"
    while ($true) {
        $inputPath = (Read-Host -Prompt "Keystore file path [$defaultKeystorePath]").Trim()
        if ([string]::IsNullOrWhiteSpace($inputPath)) {
            $keystorePath = $defaultKeystorePath
        } else {
            $keystorePath = $inputPath.Trim('"')
        }
        $keystorePath = [IO.Path]::GetFullPath($keystorePath)
        if (Test-PathInsideDirectory -Path $keystorePath -Directory $repoRoot) {
            Write-Host "That path is inside the repository folder. Please choose a folder outside '$repoRoot'." -ForegroundColor Yellow
            continue
        }
        $keystoreDir = Split-Path -Path $keystorePath -Parent
        if (-not (Test-Path -LiteralPath $keystoreDir)) {
            New-Item -ItemType Directory -Path $keystoreDir -Force | Out-Null
            Write-Host "Created folder: $keystoreDir" -ForegroundColor Green
        }
        break
    }
    Write-Host "Keystore location: $keystorePath" -ForegroundColor Green
    Write-Next "Create a new signing key, or reuse the existing file if one is already there."

    # -------------------------------------------------------------------------
    # Step 3: Create or reuse the signing key
    # -------------------------------------------------------------------------
    Write-Step -Number 3 -Total $totalSteps -Title "Create or reuse signing key"

    $aliasInput = (Read-Host -Prompt "Key alias [matinee]").Trim()
    $keyAlias = if ([string]::IsNullOrWhiteSpace($aliasInput)) { "matinee" } else { $aliasInput }

    $createNewKey = $true
    if (Test-Path -LiteralPath $keystorePath -PathType Leaf) {
        Write-Host ""
        Write-Host "WARNING: A keystore file already exists at:" -ForegroundColor Yellow
        Write-Host "  $keystorePath" -ForegroundColor Yellow
        Write-Host "If Matinee is already published with that key, replacing it breaks updates forever." -ForegroundColor Yellow
        Write-Host "  [1] Reuse the existing key (recommended)"
        Write-Host "  [2] Replace it with a brand new key"
        Write-Host "  [3] Cancel"
        while ($true) {
            $choice = (Read-Host -Prompt "Choose 1, 2, or 3 [1]").Trim()
            if ($choice -eq "" -or $choice -eq "1") {
                $createNewKey = $false
                break
            } elseif ($choice -eq "2") {
                if (Read-YesNo -Prompt "Are you sure you want to REPLACE the existing keystore file?" -DefaultYes $false) {
                    $backupPath = "$keystorePath.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
                    Copy-Item -LiteralPath $keystorePath -Destination $backupPath -Force
                    Remove-Item -LiteralPath $keystorePath -Force
                    Write-Host "Moved old copy to backup: $backupPath" -ForegroundColor Yellow
                    $createNewKey = $true
                    break
                }
            } elseif ($choice -eq "3") {
                Write-Host "Cancelled. Nothing was changed." -ForegroundColor Yellow
                exit 0
            } else {
                Write-Host "Please enter 1, 2, or 3." -ForegroundColor Yellow
            }
        }
    }

    if ($createNewKey) {
        Write-Host ""
        Write-Host "Choose a strong keystore password (at least 6 characters; 16+ recommended)." -ForegroundColor Cyan
        Write-Host "Characters will not be shown as you type. Save this password in a password manager." -ForegroundColor DarkGray
        $keystorePassword = Read-RequiredPassword -Prompt "New keystore password" -MinLength 6 -Confirm
        # PKCS12 keystores use one password for both the keystore and the key entry.
        $keyPassword = $keystorePassword

        $cnInput = (Read-Host -Prompt "Certificate name (CN) [Matinee]").Trim()
        $cn = if ([string]::IsNullOrWhiteSpace($cnInput)) { "Matinee" } else { $cnInput }
        $orgInput = (Read-Host -Prompt "Organization (O) [Matinee]").Trim()
        $org = if ([string]::IsNullOrWhiteSpace($orgInput)) { "Matinee" } else { $orgInput }
        $countryInput = (Read-Host -Prompt "Two-letter country code (C) [EG]").Trim().ToUpperInvariant()
        $country = if ([string]::IsNullOrWhiteSpace($countryInput)) { "EG" } else { $countryInput }
        if ($country -notmatch '^[A-Z]{2}$') {
            Write-Host "Using default country code EG (expected two letters)." -ForegroundColor Yellow
            $country = "EG"
        }

        $dname = "CN=$(Escape-DnValue $cn), O=$(Escape-DnValue $org), C=$country"
        $env:MATINEE_KEYSTORE_PASS = $keystorePassword
        $env:MATINEE_KEY_PASS = $keyPassword
        try {
            & $keytoolPath -genkeypair `
                -J-Duser.language=en `
                -storetype PKCS12 `
                -keystore $keystorePath `
                -storepass:env MATINEE_KEYSTORE_PASS `
                -keypass:env MATINEE_KEY_PASS `
                -alias $keyAlias `
                -keyalg RSA `
                -keysize 2048 `
                -validity 10000 `
                -dname $dname
            if ($LASTEXITCODE -ne 0) {
                throw "keytool failed to generate the signing key (exit $LASTEXITCODE)."
            }
        } finally {
            Remove-Item Env:MATINEE_KEYSTORE_PASS -ErrorAction SilentlyContinue
            Remove-Item Env:MATINEE_KEY_PASS -ErrorAction SilentlyContinue
        }
        Write-Host "Created new PKCS12 signing key (RSA 2048, valid 10,000 days) with alias '$keyAlias'." -ForegroundColor Green
    } else {
        $keystorePassword = Read-RequiredPassword -Prompt "Existing keystore password" -MinLength 1
        if (Read-YesNo -Prompt "Is the key password the same as the keystore password?" -DefaultYes $true) {
            $keyPassword = $keystorePassword
        } else {
            $keyPassword = Read-RequiredPassword -Prompt "Existing key password" -MinLength 1
        }
        Write-Host "Using existing keystore with alias '$keyAlias'." -ForegroundColor Green
    }
    Write-Next "Read the public SHA-256 certificate fingerprint from the keystore."

    # -------------------------------------------------------------------------
    # Step 4: Read the public SHA-256 certificate fingerprint
    # -------------------------------------------------------------------------
    Write-Step -Number 4 -Total $totalSteps -Title "Read certificate SHA-256 fingerprint"

    $env:MATINEE_KEYSTORE_PASS = $keystorePassword
    $prevEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $listOutput = & $keytoolPath -list -v -J-Duser.language=en -keystore $keystorePath -storepass:env MATINEE_KEYSTORE_PASS -alias $keyAlias 2>&1
        $listExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
        Remove-Item Env:MATINEE_KEYSTORE_PASS -ErrorAction SilentlyContinue
    }
    if ($listExitCode -ne 0) {
        throw "Could not read keystore entry '$keyAlias'. Check your password and alias."
    }

    $fingerprint = $null
    foreach ($line in $listOutput) {
        if ("$line" -match '^\s*SHA256:\s*([0-9A-Fa-f:]+)\s*$') {
            $fingerprint = ($Matches[1] -replace ':', '').ToLowerInvariant()
            break
        }
    }
    if (-not $fingerprint -or $fingerprint -notmatch '^[0-9a-f]{64}$') {
        throw "Could not extract a valid 64-character SHA-256 fingerprint from keytool output."
    }
    Write-Host "SHA-256 fingerprint (public, not secret):" -ForegroundColor Green
    Write-Host "  $fingerprint" -ForegroundColor White
    Write-Next "Check existing GitHub Secrets and Variables, then upload the signing configuration."

    # -------------------------------------------------------------------------
    # Step 5: Check and upload GitHub Secrets and Variable
    # -------------------------------------------------------------------------
    Write-Step -Number 5 -Total $totalSteps -Title "Upload signing config to GitHub"

    $existingItems = @()
    $existingSecretsJson = & $ghPath secret list --repo $repoName --json name 2>$null
    if ($LASTEXITCODE -eq 0 -and $existingSecretsJson) {
        $existingSecretsText = ($existingSecretsJson -join "`n").Trim()
        if (-not [string]::IsNullOrWhiteSpace($existingSecretsText)) {
            $existingSecretNames = @($existingSecretsText | ConvertFrom-Json | ForEach-Object { $_.name })
            foreach ($name in $SecretNames) {
                if ($existingSecretNames -contains $name) {
                    $existingItems += "secret: $name"
                }
            }
        }
    }
    $existingVarsJson = & $ghPath variable list --repo $repoName --json name 2>$null
    if ($LASTEXITCODE -eq 0 -and $existingVarsJson) {
        $existingVarsText = ($existingVarsJson -join "`n").Trim()
        if (-not [string]::IsNullOrWhiteSpace($existingVarsText)) {
            $existingVarNames = @($existingVarsText | ConvertFrom-Json | ForEach-Object { $_.name })
            if ($existingVarNames -contains $VariableName) {
                $existingItems += "variable: $VariableName"
            }
        }
    }

    if ($existingItems.Count -gt 0) {
        Write-Host ""
        Write-Host "The following items already exist on ${repoName}:" -ForegroundColor Yellow
        foreach ($item in $existingItems) {
            Write-Host "  - $item" -ForegroundColor Yellow
        }
        if (-not (Read-YesNo -Prompt "Replace these existing GitHub Secrets/Variables?" -DefaultYes $false)) {
            Write-Host "Cancelled before modifying GitHub. Your local keystore was kept at: $keystorePath" -ForegroundColor Yellow
            exit 0
        }
    }

    $keystoreBytes = [IO.File]::ReadAllBytes($keystorePath)
    $keystoreBase64 = [Convert]::ToBase64String($keystoreBytes)
    $keystoreBytes = $null

    Invoke-GhSecretSet -GhPath $ghPath -Repo $repoName -Name "ANDROID_KEYSTORE_BASE64" -Value $keystoreBase64
    Write-Host "Uploaded secret: ANDROID_KEYSTORE_BASE64" -ForegroundColor Green
    Invoke-GhSecretSet -GhPath $ghPath -Repo $repoName -Name "ANDROID_KEYSTORE_PASSWORD" -Value $keystorePassword
    Write-Host "Uploaded secret: ANDROID_KEYSTORE_PASSWORD" -ForegroundColor Green
    Invoke-GhSecretSet -GhPath $ghPath -Repo $repoName -Name "ANDROID_KEY_ALIAS" -Value $keyAlias
    Write-Host "Uploaded secret: ANDROID_KEY_ALIAS" -ForegroundColor Green
    Invoke-GhSecretSet -GhPath $ghPath -Repo $repoName -Name "ANDROID_KEY_PASSWORD" -Value $keyPassword
    Write-Host "Uploaded secret: ANDROID_KEY_PASSWORD" -ForegroundColor Green

    & $ghPath variable set $VariableName --repo $repoName --body $fingerprint | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to set GitHub variable '$VariableName' (exit $LASTEXITCODE)."
    }
    Write-Host "Uploaded variable: $VariableName" -ForegroundColor Green
    Write-Next "Back up your keystore and password privately, then run the Android workflow."

    # -------------------------------------------------------------------------
    # Step 6: Backup reminder and next steps
    # -------------------------------------------------------------------------
    Write-Step -Number 6 -Total $totalSteps -Title "Backup reminder and next steps"

    Write-Host "Done! GitHub Actions is now configured to sign Matinee releases." -ForegroundColor Green
    Write-Host ""
    Write-Host "IMPORTANT - Make a private backup right now:" -ForegroundColor Yellow
    Write-Host "  1. Copy this file to a private place outside this computer"
    Write-Host "     (for example, an encrypted USB drive or private cloud vault):"
    Write-Host "       $keystorePath" -ForegroundColor White
    Write-Host "  2. Save the keystore password and alias ('$keyAlias') in your password manager."
    Write-Host "  3. Do NOT commit the key to git and do NOT paste the key or password into any chat."
    Write-Host "  4. If you lose the key, Android will refuse future updates and you will have"
    Write-Host "     to uninstall Matinee first (saved videos stay in Downloads, but Matinee"
    Write-Host "     loses access to them and its history)."
    Write-Host ""
    Write-Host "Next step to complete issue #27:" -ForegroundColor Cyan
    Write-Host "  Start the 'Android' workflow on GitHub Actions (or run: gh workflow run android.yml)"
    Write-Host "  and confirm it signs the APKs and passes the SHA-256 fingerprint check:"
    Write-Host "    $fingerprint" -ForegroundColor White
} finally {
    $keystorePassword = $null
    $keyPassword = $null
    $keystoreBase64 = $null
    Remove-Item Env:MATINEE_KEYSTORE_PASS -ErrorAction SilentlyContinue
    Remove-Item Env:MATINEE_KEY_PASS -ErrorAction SilentlyContinue
}
