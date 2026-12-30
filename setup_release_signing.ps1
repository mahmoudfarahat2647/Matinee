# setup_release_signing.ps1
# Interactive setup for Matinee's fixed Android release signing key.
# Compatible with Windows PowerShell 5.1 (built into Windows).
#
# What this script does:
#   1. Checks that keytool (JDK 17+) and GitHub CLI (gh) are ready, and asks
#      you to confirm the GitHub repository.
#   2. Checks what GitHub already has, and asks before replacing any of it.
#   3. Picks a keystore path outside this repository folder.
#   4. Creates a new PKCS12 signing key (or reuses an existing one).
#   5. Tests the key and reads its public SHA-256 certificate fingerprint.
#   6. Uploads the key and passwords as GitHub Secrets and the fingerprint
#      as a GitHub Actions Variable.
#   7. Reminds you to back up the key and password privately and verify CI.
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
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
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

# Runs a program and returns its exit code, output and error text.
# Windows PowerShell 5.1 turns redirected error text into a script-stopping
# error under "Stop", so the preference is relaxed inside this function only.
function Invoke-Program {
    param(
        [string]$Path,
        [string[]]$Arguments
    )
    $ErrorActionPreference = "Continue"
    $lines = @(& $Path @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    $output = @($lines | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    $errors = @($lines | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output   = ($output -join "`n").Trim()
        Error    = ($errors -join "`n").Trim()
    }
}

# Uses the folder of this script, not the folder the terminal is in.
function Get-RepositoryRoot {
    $gitCmd = Get-Command "git" -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $result = Invoke-Program -Path $gitCmd.Source -Arguments @("-C", $PSScriptRoot, "rev-parse", "--show-toplevel")
        if ($result.ExitCode -eq 0 -and $result.Output) {
            return [IO.Path]::GetFullPath($result.Output)
        }
    }
    return [IO.Path]::GetFullPath($PSScriptRoot)
}

function Get-RepositoryName {
    param([string]$GhPath)
    Push-Location -LiteralPath $PSScriptRoot
    try {
        $result = Invoke-Program -Path $GhPath -Arguments @("repo", "view", "--json", "nameWithOwner")
    } finally {
        Pop-Location
    }
    if ($result.ExitCode -ne 0 -or -not $result.Output) {
        return $null
    }
    return ($result.Output | ConvertFrom-Json).nameWithOwner
}

# Lists the names of the repository's secrets or variables. Stops when they
# cannot be read, so existing ones are never replaced without asking.
function Get-GitHubNames {
    param(
        [string]$GhPath,
        [string]$Repo,
        [ValidateSet("secret", "variable")]
        [string]$Kind
    )
    $result = Invoke-Program -Path $GhPath -Arguments @($Kind, "list", "--repo", $Repo, "--json", "name")
    if ($result.ExitCode -ne 0) {
        throw "Could not read the ${Kind}s of $Repo, so nothing was changed. Check your connection, update GitHub CLI, and make sure your account may manage them. $($result.Error)"
    }
    if (-not $result.Output) {
        return @()
    }
    return @($result.Output | ConvertFrom-Json | ForEach-Object { $_.name })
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
    # .NET Framework opens the program's input with the console's encoding, and
    # a UTF-8 console would put an invisible byte-order mark before the secret.
    $consoleEncoding = [Console]::InputEncoding
    $hasPreamble = $consoleEncoding.GetPreamble().Length -gt 0
    try {
        if ($hasPreamble) {
            [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
        }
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
        if ($hasPreamble) {
            [Console]::InputEncoding = $consoleEncoding
        }
    }
}

$totalSteps = 7
$keystorePassword = $null
$keyPassword = $null
$keystoreBase64 = $null
$newKeystorePath = $null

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
    $repoName = Get-RepositoryName -GhPath $ghPath
    if ($repoName) {
        Write-Host "This folder belongs to: $repoName" -ForegroundColor Yellow
        if (-not (Read-YesNo -Prompt "Store the signing key and its passwords in ${repoName}?" -DefaultYes $false)) {
            $repoName = $null
        }
    }
    if (-not $repoName) {
        $repoName = (Read-Host -Prompt "Enter GitHub repository (owner/repo)").Trim()
    }
    if ($repoName -notmatch '^[^/\s]+/[^/\s]+$') {
        throw "Invalid repository name '$repoName'. Expected format: owner/repo."
    }
    Write-Host "Target repository: $repoName" -ForegroundColor Green
    Write-Host "Repository folder: $repoRoot" -ForegroundColor DarkGray
    Write-Next "Check whether GitHub already has a signing key."

    # -------------------------------------------------------------------------
    # Step 2: Ask before replacing what GitHub already has. This comes before
    # any change on this computer, so saying no leaves everything as it was.
    # -------------------------------------------------------------------------
    Write-Step -Number 2 -Total $totalSteps -Title "Check what GitHub already has"

    $secretsOnGitHub = @(Get-GitHubNames -GhPath $ghPath -Repo $repoName -Kind "secret")
    $variablesOnGitHub = @(Get-GitHubNames -GhPath $ghPath -Repo $repoName -Kind "variable")
    $existingItems = @($SecretNames | Where-Object { $secretsOnGitHub -contains $_ } | ForEach-Object { "secret: $_" })
    if ($variablesOnGitHub -contains $VariableName) {
        $existingItems += "variable: $VariableName"
    }
    if ($existingItems.Count -gt 0) {
        Write-Host "The following items already exist on ${repoName}:" -ForegroundColor Yellow
        foreach ($item in $existingItems) {
            Write-Host "  - $item" -ForegroundColor Yellow
        }
        Write-Host "Replacing them with a different key means uninstalling Matinee before its next version." -ForegroundColor Yellow
        if (-not (Read-YesNo -Prompt "Replace these existing GitHub Secrets/Variables?" -DefaultYes $false)) {
            Write-Host "Cancelled. Nothing was changed on GitHub or on this computer." -ForegroundColor Yellow
            exit 0
        }
    } else {
        Write-Host "GitHub has no signing key for $repoName yet." -ForegroundColor Green
    }
    Write-Next "Choose where to store the signing key file outside the repository folder."

    # -------------------------------------------------------------------------
    # Step 3: Choose keystore location outside the repository
    # -------------------------------------------------------------------------
    Write-Step -Number 3 -Total $totalSteps -Title "Choose keystore location"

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
    # Step 4: Create or reuse the signing key
    # -------------------------------------------------------------------------
    Write-Step -Number 4 -Total $totalSteps -Title "Create or reuse signing key"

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

    $activeKeystorePath = $keystorePath
    if ($createNewKey) {
        # The new key gets its final name only after it was tested, so a failure
        # never leaves this computer without the old one.
        $newKeystorePath = "$keystorePath.new.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        $activeKeystorePath = $newKeystorePath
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
                '-J-Duser.language=en' `
                -storetype PKCS12 `
                -keystore $activeKeystorePath `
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
    Write-Next "Test the key and read its public SHA-256 certificate fingerprint."

    # -------------------------------------------------------------------------
    # Step 5: Test the key and read its public SHA-256 certificate fingerprint
    # -------------------------------------------------------------------------
    Write-Step -Number 5 -Total $totalSteps -Title "Test the key and read its SHA-256 fingerprint"

    $env:MATINEE_KEYSTORE_PASS = $keystorePassword
    $env:MATINEE_KEY_PASS = $keyPassword
    try {
        $listResult = Invoke-Program -Path $keytoolPath -Arguments @(
            "-list", "-v", "-J-Duser.language=en",
            "-keystore", $activeKeystorePath,
            "-storepass:env", "MATINEE_KEYSTORE_PASS",
            "-alias", $keyAlias
        )
        if ($listResult.ExitCode -ne 0) {
            throw "Could not read keystore entry '$keyAlias'. Check your password and alias. GitHub was not changed."
        }
        # A certificate request is signed with the private key, so it fails when
        # the key password is wrong or the alias holds only a certificate.
        $keyResult = Invoke-Program -Path $keytoolPath -Arguments @(
            "-certreq", "-J-Duser.language=en",
            "-keystore", $activeKeystorePath,
            "-storepass:env", "MATINEE_KEYSTORE_PASS",
            "-keypass:env", "MATINEE_KEY_PASS",
            "-alias", $keyAlias
        )
        if ($keyResult.ExitCode -ne 0) {
            throw "Could not use the private key '$keyAlias'. Check the key password and alias. GitHub was not changed."
        }
    } finally {
        Remove-Item Env:MATINEE_KEYSTORE_PASS -ErrorAction SilentlyContinue
        Remove-Item Env:MATINEE_KEY_PASS -ErrorAction SilentlyContinue
    }
    if ("$($keyResult.Output) $($keyResult.Error)" -match 'Ignoring user-specified -keypass') {
        # keytool ignores a separate key password for PKCS12, but Gradle does not.
        $keyPassword = $keystorePassword
        Write-Host "This keystore type has no separate key password; using the keystore password." -ForegroundColor Yellow
    }
    Write-Host "The key and its passwords work." -ForegroundColor Green

    $fingerprint = $null
    foreach ($line in ($listResult.Output -split "`r?`n")) {
        if ($line -match '^\s*SHA256:\s*([0-9A-Fa-f:]+)\s*$') {
            $fingerprint = ($Matches[1] -replace ':', '').ToLowerInvariant()
            break
        }
    }
    if (-not $fingerprint -or $fingerprint -notmatch '^[0-9a-f]{64}$') {
        throw "Could not extract a valid 64-character SHA-256 fingerprint from keytool output."
    }
    Write-Host "SHA-256 fingerprint (public, not secret):" -ForegroundColor Green
    Write-Host "  $fingerprint" -ForegroundColor White

    if ($createNewKey) {
        if (Test-Path -LiteralPath $keystorePath -PathType Leaf) {
            $backupPath = "$keystorePath.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            Move-Item -LiteralPath $keystorePath -Destination $backupPath
            Write-Host "Moved the old key to: $backupPath" -ForegroundColor Yellow
        }
        Move-Item -LiteralPath $newKeystorePath -Destination $keystorePath
        Write-Host "Saved the new key to: $keystorePath" -ForegroundColor Green
    }
    Write-Next "Upload the signing configuration to GitHub."

    # -------------------------------------------------------------------------
    # Step 6: Upload GitHub Secrets and Variable
    # -------------------------------------------------------------------------
    Write-Step -Number 6 -Total $totalSteps -Title "Upload signing config to GitHub"

    $keystoreBytes = [IO.File]::ReadAllBytes($keystorePath)
    $keystoreBase64 = [Convert]::ToBase64String($keystoreBytes)
    $keystoreBytes = $null

    try {
        # The fingerprint goes first: until the matching key is there too, the
        # workflow refuses to publish.
        $variableResult = Invoke-Program -Path $ghPath -Arguments @("variable", "set", $VariableName, "--repo", $repoName, "--body", $fingerprint)
        if ($variableResult.ExitCode -ne 0) {
            throw "Failed to set GitHub variable '$VariableName' (exit $($variableResult.ExitCode)). $($variableResult.Error)"
        }
        Write-Host "Uploaded variable: $VariableName" -ForegroundColor Green
        $secretValues = @{
            "ANDROID_KEYSTORE_BASE64"   = $keystoreBase64
            "ANDROID_KEYSTORE_PASSWORD" = $keystorePassword
            "ANDROID_KEY_ALIAS"         = $keyAlias
            "ANDROID_KEY_PASSWORD"      = $keyPassword
        }
        foreach ($name in $SecretNames) {
            Invoke-GhSecretSet -GhPath $ghPath -Repo $repoName -Name $name -Value $secretValues[$name]
            Write-Host "Uploaded secret: $name" -ForegroundColor Green
        }
    } catch {
        Write-Host ""
        Write-Host "The upload stopped, so GitHub may hold only part of the signing setup." -ForegroundColor Red
        Write-Host "Releases may fail until it is complete. To finish it:" -ForegroundColor Yellow
        Write-Host "  1. Fix the problem shown below."
        Write-Host "  2. Run this script again and choose to reuse the existing key:"
        Write-Host "       $keystorePath" -ForegroundColor White
        throw
    } finally {
        $secretValues = $null
    }
    Write-Next "Back up your keystore and password privately, then run the Android workflow."

    # -------------------------------------------------------------------------
    # Step 7: Backup reminder and next steps
    # -------------------------------------------------------------------------
    Write-Step -Number 7 -Total $totalSteps -Title "Backup reminder and next steps"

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
    Write-Host "  Start the 'Android' workflow for the main branch, the only one that uses the key"
    Write-Host "  (on GitHub Actions, or run: gh workflow run android.yml --ref main --repo $repoName)"
    Write-Host "  and confirm it signs the APKs and passes the SHA-256 fingerprint check:"
    Write-Host "    $fingerprint" -ForegroundColor White
} finally {
    $keystorePassword = $null
    $keyPassword = $null
    $keystoreBase64 = $null
    if ($newKeystorePath -and (Test-Path -LiteralPath $newKeystorePath)) {
        Remove-Item -LiteralPath $newKeystorePath -Force
    }
    Remove-Item Env:MATINEE_KEYSTORE_PASS -ErrorAction SilentlyContinue
    Remove-Item Env:MATINEE_KEY_PASS -ErrorAction SilentlyContinue
}
