# Tests setup_release_signing.ps1 with the real keytool and a fake GitHub CLI,
# so no key ever leaves the machine. CI runs it on Windows PowerShell 5.1.
#
# -FakeGhDirectory: folder with a ready-made fake "gh". By default one is
# compiled here, which needs Windows PowerShell.

param([string]$FakeGhDirectory)

$ErrorActionPreference = "Stop"

$root = Join-Path ([IO.Path]::GetTempPath()) "matinee-signing-test-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null

if (-not $FakeGhDirectory) {
    $FakeGhDirectory = Join-Path $root "bin"
    New-Item -ItemType Directory -Path $FakeGhDirectory | Out-Null
    # Stores what it is given in FAKE_GH_STATE, fails for the command named in
    # FAKE_GH_FAIL, and names the repository after the current folder.
    Add-Type -OutputType ConsoleApplication -OutputAssembly (Join-Path $FakeGhDirectory "gh.exe") -TypeDefinition @'
using System;
using System.IO;
using System.Linq;

public static class FakeGh
{
    public static int Main(string[] args)
    {
        string state = Environment.GetEnvironmentVariable("FAKE_GH_STATE");
        string fail = Environment.GetEnvironmentVariable("FAKE_GH_FAIL");
        string call = string.Join(" ", args);
        File.AppendAllText(Path.Combine(state, "calls.log"), call + "\n");
        if (!string.IsNullOrEmpty(fail) && call.StartsWith(fail))
        {
            Console.Error.WriteLine("fake gh failure");
            return 1;
        }
        string command = args[0] + " " + args[1];
        if (command == "repo view")
        {
            Console.WriteLine("{\"nameWithOwner\":\"owner/" + Path.GetFileName(Directory.GetCurrentDirectory()) + "\"}");
        }
        else if (command == "secret list" || command == "variable list")
        {
            var names = Directory.GetFiles(state, args[0] + "-*")
                .Select(f => "{\"name\":\"" + Path.GetFileName(f).Substring(args[0].Length + 1) + "\"}");
            Console.WriteLine("[" + string.Join(",", names) + "]");
        }
        else if (command == "secret set")
        {
            using (var file = File.Create(Path.Combine(state, "secret-" + args[2])))
            {
                Console.OpenStandardInput().CopyTo(file);
            }
        }
        else if (command == "variable set")
        {
            File.WriteAllText(Path.Combine(state, "variable-" + args[2]), args[6]);
        }
        return 0;
    }
}
'@
}
$env:PATH = $FakeGhDirectory + [IO.Path]::PathSeparator + $env:PATH

$source = Join-Path $PSScriptRoot "../../setup_release_signing.ps1"
$storePassword = "store-password-1"
$script:failures = 0

# Replaces the prompts: the first pattern that matches gives the answer, an
# array gives one answer per question, and anything else is answered with Enter.
function global:Read-Host {
    param([string]$Prompt, [switch]$AsSecureString)
    $global:Asked += $Prompt
    if ($global:Asked.Count -gt 50) {
        throw "The script keeps asking: $Prompt"
    }
    $answer = ""
    foreach ($pattern in @($global:Answers.Keys)) {
        if ($Prompt -match $pattern) {
            $answer = $global:Answers[$pattern]
            if ($answer -is [array]) {
                $global:Answers[$pattern] = @($answer | Select-Object -Skip 1)
                $answer = "$($answer | Select-Object -First 1)"
            }
            break
        }
    }
    if ($AsSecureString) {
        return ConvertTo-SecureString -String $answer -AsPlainText -Force
    }
    return $answer
}

function New-Sandbox {
    $dir = Join-Path $root ([Guid]::NewGuid().ToString('N'))
    $sandbox = @{
        State    = Join-Path $dir "state"
        Checkout = Join-Path $dir "matinee"
        Other    = Join-Path $dir "other-project"
        Keys     = Join-Path $dir "keys"
        Key      = Join-Path (Join-Path $dir "keys") "release.jks"
    }
    foreach ($name in "State", "Checkout", "Other", "Keys") {
        New-Item -ItemType Directory -Path $sandbox[$name] | Out-Null
    }
    Copy-Item -LiteralPath $source -Destination $sandbox.Checkout
    return $sandbox
}

function New-TestKey {
    param([string]$Path, [string]$Type, [string]$KeyPassword)
    $ErrorActionPreference = "Continue"
    & keytool -genkeypair -storetype $Type -keystore $Path -storepass $storePassword -keypass $KeyPassword `
        -alias matinee -keyalg RSA -keysize 2048 -dname "CN=Test" 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not make a test key"
    }
}

# Runs the script from a folder that is not its own. Returns the error, if any.
function Invoke-Setup {
    param($Sandbox, [hashtable]$Answers, [string]$Fail = "")
    $global:Asked = @()
    $global:Answers = @{
        '^Store the signing key'    = 'y'
        '^Keystore file path'       = $Sandbox.Key
        '^(New|Existing) keystore password|^Confirm password' = $storePassword
    }
    foreach ($key in $Answers.Keys) {
        $global:Answers[$key] = $Answers[$key]
    }
    $env:FAKE_GH_STATE = $Sandbox.State
    $env:FAKE_GH_FAIL = $Fail
    Push-Location -LiteralPath $Sandbox.Other
    try {
        & (Join-Path $Sandbox.Checkout "setup_release_signing.ps1") | Out-Null
        return ""
    } catch {
        return "$_"
    } finally {
        Pop-Location
    }
}

function Get-Stored {
    param($Sandbox, [string]$Name)
    # Latin-1 keeps every byte visible, so a byte-order mark is not hidden.
    return [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes((Join-Path $Sandbox.State $Name)))
}

function Get-FileText {
    param([string]$Path)
    return [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path))
}

function Get-UploadCount {
    param($Sandbox)
    return @(Get-Content -LiteralPath (Join-Path $Sandbox.State "calls.log") | Where-Object { $_ -match '^(secret|variable) set ' }).Count
}

function Assert-Equal {
    param($Expected, $Actual, [string]$What)
    if ("$Expected" -cne "$Actual") {
        throw "${What}: expected '$Expected', got '$Actual'"
    }
}

function Assert-Match {
    param([string]$Pattern, [string]$Actual, [string]$What)
    if ($Actual -notmatch $Pattern) {
        throw "${What}: expected a match for '$Pattern', got '$Actual'"
    }
}

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        Write-Host "PASS $Name" -ForegroundColor Green
    } catch {
        $script:failures++
        Write-Host "FAIL $Name - $_" -ForegroundColor Red
    }
}

function Assert-NewKeyUploaded {
    param($Sandbox)
    Assert-Equal (Get-FileText $Sandbox.Key) (Get-Stored $Sandbox "secret-ANDROID_KEYSTORE_BASE64") "keystore"
    Assert-Equal $storePassword (Get-Stored $Sandbox "secret-ANDROID_KEYSTORE_PASSWORD") "keystore password"
    Assert-Equal $storePassword (Get-Stored $Sandbox "secret-ANDROID_KEY_PASSWORD") "key password"
    Assert-Equal "matinee" (Get-Stored $Sandbox "secret-ANDROID_KEY_ALIAS") "alias"
    Assert-Match '^[0-9a-f]{64}$' (Get-Stored $Sandbox "variable-ANDROID_CERT_SHA256") "fingerprint"
}

try {
    Test-Case "creates a key and uploads it to the repository of the script" {
        $s = New-Sandbox
        Assert-Equal "" (Invoke-Setup $s @{}) "error"
        Assert-NewKeyUploaded $s
        $calls = Get-Content -LiteralPath (Join-Path $s.State "calls.log") | Where-Object { $_ -match ' set ' }
        Assert-Equal 5 @($calls).Count "uploads"
        foreach ($call in $calls) {
            Assert-Match '--repo owner/matinee( |$)' $call "target"
        }
        Assert-Match '^variable set' $calls[0] "first upload"
        Assert-Equal 1 @(Get-ChildItem -LiteralPath $s.Keys).Count "files next to the key"
    }

    Test-Case "uploads no byte-order mark from a UTF-8 console" {
        $s = New-Sandbox
        $before = [Console]::InputEncoding
        [Console]::InputEncoding = [Text.Encoding]::UTF8
        try {
            Assert-Equal "" (Invoke-Setup $s @{}) "error"
        } finally {
            [Console]::InputEncoding = $before
        }
        Assert-NewKeyUploaded $s
    }

    Test-Case "asks for the repository when the detected one is refused" {
        $s = New-Sandbox
        Assert-Equal "" (Invoke-Setup $s @{ '^Store the signing key' = 'n'; '^Enter GitHub repository' = 'me/app' }) "error"
        Assert-Match 'secret set ANDROID_KEY_ALIAS --repo me/app' ((Get-Content -LiteralPath (Join-Path $s.State "calls.log")) -join "`n") "calls"
    }

    Test-Case "refuses a key inside the script's repository" {
        $s = New-Sandbox
        $inside = Join-Path $s.Checkout "release.jks"
        Assert-Equal "" (Invoke-Setup $s @{ '^Keystore file path' = @($inside, $s.Key) }) "error"
        Assert-Equal $false (Test-Path -LiteralPath $inside) "key inside the repository"
        Assert-NewKeyUploaded $s
    }

    foreach ($kind in "secret", "variable") {
        Test-Case "stops when the $kind list cannot be read" {
            $s = New-Sandbox
            Assert-Match "Could not read the ${kind}s" (Invoke-Setup $s @{} -Fail "$kind list") "error"
            Assert-Equal 0 (Get-UploadCount $s) "uploads"
            Assert-Equal $false (Test-Path -LiteralPath $s.Key) "key made"
        }
    }

    Test-Case "keeps the local key when replacing on GitHub is declined" {
        $s = New-Sandbox
        New-TestKey $s.Key PKCS12 $storePassword
        $before = Get-FileText $s.Key
        Set-Content -LiteralPath (Join-Path $s.State "secret-ANDROID_KEY_ALIAS") -Value "old"
        Assert-Equal "" (Invoke-Setup $s @{ '^Choose 1' = '2'; '^Are you sure' = 'y' }) "error"
        Assert-Match 'Replace these existing GitHub' ($global:Asked -join "`n") "questions"
        Assert-Equal 0 (Get-UploadCount $s) "uploads"
        Assert-Equal $before (Get-FileText $s.Key) "local key"
        Assert-Equal 1 @(Get-ChildItem -LiteralPath $s.Keys).Count "files next to the key"
    }

    Test-Case "keeps a backup when the local key is replaced" {
        $s = New-Sandbox
        New-TestKey $s.Key PKCS12 $storePassword
        $before = Get-FileText $s.Key
        Assert-Equal "" (Invoke-Setup $s @{ '^Choose 1' = '2'; '^Are you sure' = 'y' }) "error"
        Assert-NewKeyUploaded $s
        $backups = @(Get-ChildItem -LiteralPath $s.Keys | Where-Object { $_.Name -like "*.bak.*" })
        Assert-Equal 1 $backups.Count "backups"
        Assert-Equal $before (Get-FileText $backups[0].FullName) "backup"
    }

    Test-Case "keeps the local key when making a new one fails" {
        $s = New-Sandbox
        New-TestKey $s.Key PKCS12 $storePassword
        $before = Get-FileText $s.Key
        $options = $env:JAVA_TOOL_OPTIONS
        $env:JAVA_TOOL_OPTIONS = "-Xno-such-option"
        try {
            Assert-Match 'keytool failed' (Invoke-Setup $s @{ '^Choose 1' = '2'; '^Are you sure' = 'y' }) "error"
        } finally {
            $env:JAVA_TOOL_OPTIONS = $options
        }
        Assert-Equal $before (Get-FileText $s.Key) "local key"
        Assert-Equal 0 (Get-UploadCount $s) "uploads"
    }

    Test-Case "reuses a key with its own password" {
        $s = New-Sandbox
        New-TestKey $s.Key JKS "key-password-1"
        Assert-Equal "" (Invoke-Setup $s @{ '^Is the key password' = 'n'; '^Existing key password' = 'key-password-1' }) "error"
        Assert-Equal "key-password-1" (Get-Stored $s "secret-ANDROID_KEY_PASSWORD") "key password"
        Assert-Equal (Get-FileText $s.Key) (Get-Stored $s "secret-ANDROID_KEYSTORE_BASE64") "keystore"
    }

    Test-Case "uploads nothing when the key password is wrong" {
        $s = New-Sandbox
        New-TestKey $s.Key JKS "key-password-1"
        Assert-Match 'Could not use the private key' (Invoke-Setup $s @{ '^Is the key password' = 'n'; '^Existing key password' = 'wrong-password' }) "error"
        Assert-Equal 0 (Get-UploadCount $s) "uploads"
    }

    Test-Case "uses the keystore password when PKCS12 has no other" {
        $s = New-Sandbox
        New-TestKey $s.Key PKCS12 $storePassword
        Assert-Equal "" (Invoke-Setup $s @{ '^Is the key password' = 'n'; '^Existing key password' = 'wrong-password' }) "error"
        Assert-Equal $storePassword (Get-Stored $s "secret-ANDROID_KEY_PASSWORD") "key password"
    }

    Test-Case "can be finished with the same key after the upload stopped" {
        $s = New-Sandbox
        Assert-Match "ANDROID_KEYSTORE_PASSWORD" (Invoke-Setup $s @{} -Fail "secret set ANDROID_KEYSTORE_PASSWORD") "error"
        $key = Get-FileText $s.Key
        Assert-Equal "" (Invoke-Setup $s @{ '^Replace these' = 'y'; '^Choose 1' = '1' }) "error"
        Assert-Equal $key (Get-FileText $s.Key) "local key"
        Assert-NewKeyUploaded $s
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures -gt 0) {
    Write-Host "$($script:failures) test(s) failed" -ForegroundColor Red
    exit 1
}
Write-Host "All tests passed" -ForegroundColor Green
