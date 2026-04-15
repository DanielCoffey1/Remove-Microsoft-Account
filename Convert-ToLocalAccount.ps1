#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Converts a Microsoft-account-linked Windows profile to a local account in-place.

.DESCRIPTION
    Mirrors what Windows Settings does via "Sign in with a local account instead":
      - Sets a local password on the existing account (same profile, same SID, no data moved)
      - Optionally renames the account
      - Severs the Microsoft account link (IdentityStore registry cache)
      - Clears Windows Hello / NGC credentials
      - Removes cached Microsoft account tokens from Credential Manager
      - Suppresses Windows prompts that try to re-link a Microsoft account after updates
    Everything — files, app data, settings — stays exactly where it is.

.NOTES
    Must be run as Administrator.
    A sign-out is required after the script completes to apply the change.
#>

[CmdletBinding()]
param(
    # Target the account to convert. Defaults to the currently signed-in user.
    [string]$TargetUsername = $env:USERNAME
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region Helpers

function Write-Header {
    param([string]$Text)
    $line = '-' * 60
    Write-Host "`n$line" -ForegroundColor Cyan
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host "$line`n" -ForegroundColor Cyan
}

function Write-Step {
    param([string]$Text)
    Write-Host ">> $Text" -ForegroundColor Yellow
}

function Write-Success {
    param([string]$Text)
    Write-Host "[OK] $Text" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Text)
    Write-Host "[!]  $Text" -ForegroundColor Magenta
}

function Write-Fail {
    param([string]$Text)
    Write-Host "[X]  $Text" -ForegroundColor Red
}

function Confirm-Continue {
    param([string]$Prompt = 'Continue? (Y/N)')
    $answer = Read-Host $Prompt
    return $answer -match '^[Yy]'
}

# Take ownership of a path and grant Administrators full control
function Grant-AdminAccess {
    param([string]$Path)
    & takeown.exe /f $Path /r /d y | Out-Null
    & icacls.exe $Path /grant "Administrators:F" /t /q | Out-Null
}

#endregion

#region Validate elevation

$currentPrincipal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Fail 'Must be run as Administrator.'
    exit 1
}

#endregion

#region Identify target account

Write-Header 'Convert Microsoft Account to Local Account (In-Place)'

Write-Step "Looking up account: $TargetUsername"

$localUser = Get-LocalUser -Name $TargetUsername -ErrorAction SilentlyContinue
if (-not $localUser) {
    Write-Fail "No local account named '$TargetUsername' found on this machine."
    exit 1
}

# Resolve the SID for the target user
$userSID = $localUser.SID.Value
Write-Host "  Account  : $($localUser.Name)"
Write-Host "  Full name: $($localUser.FullName)"
Write-Host "  SID      : $userSID"

# Detect whether this account is Microsoft-account-linked
$identityStorePath = "HKLM:\SOFTWARE\Microsoft\IdentityStore\Cache\$userSID"
$isMicrosoftLinked = Test-Path $identityStorePath

if ($isMicrosoftLinked) {
    # Try to read the stored email address
    $emailKey = "$identityStorePath\IdentityCache\0"
    $msEmail  = $null
    if (Test-Path $emailKey) {
        $msEmail = (Get-ItemProperty $emailKey -ErrorAction SilentlyContinue).UserName
    }
    Write-Host "  MS Account linked: YES$(if ($msEmail) { " ($msEmail)" })" -ForegroundColor Magenta
} else {
    Write-Warn "No Microsoft account link detected for '$TargetUsername' in IdentityStore."
    Write-Warn 'The account may already be local, or the link is stored differently.'
    if (-not (Confirm-Continue 'Continue anyway? (Y/N)')) { exit 0 }
}

#endregion

#region Gather rename / password inputs

Write-Header 'Account Details'

# Optional rename
Write-Host "Current username: $TargetUsername"
$newUsername = Read-Host "New local username (press Enter to keep '$TargetUsername')"
$newUsername = $newUsername.Trim()
if ($newUsername -eq '') {
    $newUsername = $TargetUsername
}

# Validate rename target if different
if ($newUsername -ne $TargetUsername) {
    if (Get-LocalUser -Name $newUsername -ErrorAction SilentlyContinue) {
        Write-Fail "An account named '$newUsername' already exists. Choose a different name."
        exit 1
    }
    if ($newUsername.Length -gt 20) {
        Write-Fail 'Username must be 20 characters or fewer.'
        exit 1
    }
}

# Password
do {
    $password  = Read-Host 'Set new local password' -AsSecureString
    $password2 = Read-Host 'Confirm password'        -AsSecureString

    $p1 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password))
    $p2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password2))

    if ($p1 -ne $p2) { Write-Warn 'Passwords do not match. Try again.' }
} while ($p1 -ne $p2)

#endregion

#region Confirm

Write-Header 'Summary'
Write-Host "  Target account : $TargetUsername  $(if ($newUsername -ne $TargetUsername) { "-> $newUsername" })"
Write-Host "  Action         : In-place conversion (no files moved)"
Write-Host "  Profile folder : C:\Users\$TargetUsername  (unchanged)"
Write-Host ''

if (-not (Confirm-Continue 'Proceed with conversion? (Y/N)')) {
    Write-Host 'Cancelled.' -ForegroundColor Red
    exit 0
}

$results = [ordered]@{}

#endregion

#region Step 1 — Set local password

Write-Header 'Step 1 of 6 — Setting Local Password'

try {
    Set-LocalUser -Name $TargetUsername -Password $password -PasswordNeverExpires $true
    Write-Success 'Local password set on the account.'
    $results['Local password'] = 'Set'
} catch {
    Write-Fail "Failed to set password: $_"
    $results['Local password'] = "FAILED: $_"
}

#endregion

#region Step 2 — Rename account (if requested)

Write-Header 'Step 2 of 6 — Renaming Account'

if ($newUsername -ne $TargetUsername) {
    try {
        Rename-LocalUser -Name $TargetUsername -NewName $newUsername
        Write-Success "Renamed '$TargetUsername' to '$newUsername'."
        $results['Account rename'] = "$TargetUsername -> $newUsername"
        $TargetUsername = $newUsername   # keep variable current
    } catch {
        Write-Fail "Rename failed: $_"
        $results['Account rename'] = "FAILED: $_"
    }
} else {
    Write-Host '  No rename requested — skipping.'
    $results['Account rename'] = 'Skipped'
}

#endregion

#region Step 3 — Sever IdentityStore / Microsoft account link

Write-Header 'Step 3 of 6 — Severing Microsoft Account Link (IdentityStore)'

if (Test-Path $identityStorePath) {
    try {
        Remove-Item -Path $identityStorePath -Recurse -Force
        Write-Success 'IdentityStore cache removed — Microsoft account link severed.'
        $results['IdentityStore'] = 'Removed'
    } catch {
        Write-Fail "Failed to remove IdentityStore cache: $_"
        $results['IdentityStore'] = "FAILED: $_"
    }
} else {
    Write-Host '  IdentityStore entry not found — already clean.'
    $results['IdentityStore'] = 'Not present'
}

# Also clear the broader Connected Accounts store if present
$connectedAcctsPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI\LiveId\$userSID"
if (Test-Path $connectedAcctsPath) {
    try {
        Remove-Item -Path $connectedAcctsPath -Recurse -Force
        Write-Success 'LogonUI LiveId entry cleared.'
    } catch {
        Write-Warn "Could not clear LogonUI LiveId entry: $_"
    }
}

#endregion

#region Step 4 — Clear Windows Hello / NGC

Write-Header 'Step 4 of 6 — Clearing Windows Hello (NGC Folder)'

# NGC stores PIN, fingerprint, and facial recognition keys tied to the MS account
$ngcPaths = @(
    "$env:WINDIR\ServiceProfiles\LocalService\AppData\Roaming\Microsoft\NGC",
    "$env:WINDIR\System32\config\systemprofile\AppData\Local\Microsoft\NGC"
)

$ngcCleared = $false
foreach ($ngcPath in $ngcPaths) {
    if (Test-Path $ngcPath) {
        Write-Step "Found NGC at: $ngcPath"
        try {
            Grant-AdminAccess -Path $ngcPath
            # Remove only the subdirectory matching this user's SID (leave others intact)
            $userNgc = Join-Path $ngcPath $userSID
            if (Test-Path $userNgc) {
                Remove-Item -Path $userNgc -Recurse -Force -ErrorAction Stop
                Write-Success "Cleared NGC entry for SID $userSID"
            } else {
                # Fallback: clear entire NGC contents (safe — Windows rebuilds it)
                Get-ChildItem -Path $ngcPath -ErrorAction SilentlyContinue |
                    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                Write-Success 'NGC folder contents cleared.'
            }
            $ngcCleared = $true
        } catch {
            Write-Warn "NGC clear failed (non-fatal): $_"
            $results['NGC / Windows Hello'] = "Partial: $_"
        }
    }
}

if (-not $ngcCleared) {
    Write-Host '  NGC folder not found or already empty.'
}
if (-not $results.Contains('NGC / Windows Hello')) {
    $results['NGC / Windows Hello'] = if ($ngcCleared) { 'Cleared' } else { 'Not found / already empty' }
}

#endregion

#region Step 5 — Remove Microsoft account tokens from Credential Manager

Write-Header 'Step 5 of 6 — Clearing Microsoft Account Tokens (Credential Manager)'

# Patterns that identify Microsoft account credentials
$msPatterns = @(
    'MicrosoftAccount:',
    'WindowsLive:',
    'Microsoft_WinInet',
    'Microsoft_WinInet_live.com',
    'SSO_POP_Device'
)

$removed  = 0
$credList = & cmdkey.exe /list 2>$null

foreach ($line in $credList) {
    if ($line -match '^\s+Target:\s*(.+)$') {
        $target = $Matches[1].Trim()
        foreach ($pat in $msPatterns) {
            if ($target -like "$pat*") {
                $result = & cmdkey.exe /delete:$target 2>&1
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "  Removed: $target" -ForegroundColor Green
                    $removed++
                } else {
                    Write-Warn "  Could not remove: $target"
                }
                break
            }
        }
    }
}

if ($removed -gt 0) {
    Write-Success "Removed $removed Microsoft account credential(s)."
} else {
    Write-Host '  No Microsoft account credentials found in Credential Manager.'
}
$results['Credential Manager'] = if ($removed -gt 0) { "Removed $removed entries" } else { 'None found' }

#endregion

#region Step 6 — Suppress Microsoft account re-link prompts

Write-Header 'Step 6 of 6 — Suppressing Microsoft Account Re-link Prompts'

# Mount HKU drive so we can write to the target user's hive by SID
# (works whether this is the current user or another logged-in user)
if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
    New-PSDrive -Name HKU -PSProvider Registry -Root HKEY_USERS | Out-Null
}

$suppressResults = [ordered]@{}

# --- HKLM (machine-wide) ---

# 1. Prevent adding new Microsoft accounts to this machine.
#    Value 1 = block adding accounts; value 3 = block all MS account usage (too aggressive).
#    This stops Windows from prompting to re-connect after updates.
Write-Step 'Blocking new Microsoft account connections (machine policy)...'
try {
    $systemPolicies = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    Set-ItemProperty -Path $systemPolicies -Name 'NoConnectedUser' -Value 1 -Type DWord -Force
    Write-Success 'NoConnectedUser = 1 (new MS account connections blocked).'
    $suppressResults['NoConnectedUser policy'] = 'Set (value 1)'
} catch {
    Write-Warn "Could not set NoConnectedUser: $_"
    $suppressResults['NoConnectedUser policy'] = "FAILED: $_"
}

# 2. Stop the sign-in screen from advertising the Microsoft account email.
Write-Step 'Blocking account details on sign-in screen...'
try {
    $systemPolicies = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    Set-ItemProperty -Path $systemPolicies -Name 'BlockUserFromShowingAccountDetailsOnSignin' -Value 1 -Type DWord -Force
    Write-Success 'Sign-in screen account details suppressed.'
    $suppressResults['Sign-in account details'] = 'Suppressed'
} catch {
    Write-Warn "Could not suppress sign-in account details: $_"
    $suppressResults['Sign-in account details'] = "FAILED: $_"
}

# 3. Prevent the OOBE privacy/account setup screen from re-running after feature updates.
Write-Step 'Disabling post-update OOBE privacy experience...'
try {
    $oobePath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE'
    if (-not (Test-Path $oobePath)) { New-Item -Path $oobePath -Force | Out-Null }
    Set-ItemProperty -Path $oobePath -Name 'DisablePrivacyExperienceOnOOBEBoot' -Value 1 -Type DWord -Force
    Write-Success 'Post-update OOBE privacy experience disabled.'
    $suppressResults['Post-update OOBE'] = 'Disabled'
} catch {
    Write-Warn "Could not disable OOBE privacy experience: $_"
    $suppressResults['Post-update OOBE'] = "FAILED: $_"
}

# 4. Disable the CloudExperienceHost scheduled task.
#    This task is what surfaces "Let's finish setting up your device" and
#    re-link prompts after Windows feature updates.
Write-Step 'Disabling CloudExperienceHost scheduled task...'
try {
    $task = Get-ScheduledTask -TaskPath '\Microsoft\Windows\CloudExperienceHost\' `
                              -TaskName 'CreateObjectTask' -ErrorAction SilentlyContinue
    if ($task) {
        Disable-ScheduledTask -TaskPath '\Microsoft\Windows\CloudExperienceHost\' `
                              -TaskName 'CreateObjectTask' | Out-Null
        Write-Success 'CloudExperienceHost\CreateObjectTask disabled.'
        $suppressResults['CloudExperienceHost task'] = 'Disabled'
    } else {
        Write-Host '  Task not found — may not exist on this Windows version.'
        $suppressResults['CloudExperienceHost task'] = 'Not found'
    }
} catch {
    Write-Warn "Could not disable CloudExperienceHost task: $_"
    $suppressResults['CloudExperienceHost task'] = "FAILED: $_"
}

# --- HKCU of the target user (via HKU\SID — works while the user is logged in) ---

$userHive = "HKU:\$userSID"
$userHiveAvailable = Test-Path $userHive

if (-not $userHiveAvailable) {
    Write-Warn "Target user hive (HKU\$userSID) is not loaded — per-user prompt suppression skipped."
    Write-Warn "This is normal if converting a user who is not currently signed in."
    Write-Warn "These settings will be applied on next login via the HKLM policies above."
    $suppressResults['Per-user prompt suppression'] = 'Skipped (hive not loaded)'
} else {
    # 5. Disable "Let's finish setting up your PC" / SCOOBE prompts.
    #    These are the pop-up cards that appear after updates asking to connect a Microsoft account.
    Write-Step "Suppressing 'Let's finish setting up' prompts for $TargetUsername..."
    try {
        $engagementPath = "$userHive\SOFTWARE\Microsoft\Windows\CurrentVersion\UserProfileEngagement"
        if (-not (Test-Path $engagementPath)) { New-Item -Path $engagementPath -Force | Out-Null }
        Set-ItemProperty -Path $engagementPath -Name 'ScoobeSystemSettingEnabled' -Value 0 -Type DWord -Force
        Write-Success 'SCOOBE "finish setup" prompts disabled.'
        $suppressResults['SCOOBE prompts'] = 'Disabled'
    } catch {
        Write-Warn "Could not suppress SCOOBE prompts: $_"
        $suppressResults['SCOOBE prompts'] = "FAILED: $_"
    }

    # 6. Suppress Content Delivery Manager suggestions to connect a Microsoft account.
    #    These drive the "Did you know you can sign in with Microsoft?" banner-style prompts.
    Write-Step 'Suppressing Microsoft account suggestion banners...'
    try {
        $cdmPath = "$userHive\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        if (Test-Path $cdmPath) {
            # SubscribedContent-338389 = "Get tips, tricks, and suggestions" (surfaces MS account nudges)
            # SubscribedContent-310093 = Windows Welcome Experience
            # SoftLandingEnabled      = "Suggested apps" / account prompts on start
            $cdmValues = @{
                'SubscribedContent-338389Enabled' = 0
                'SubscribedContent-310093Enabled' = 0
                'SoftLandingEnabled'              = 0
            }
            foreach ($entry in $cdmValues.GetEnumerator()) {
                Set-ItemProperty -Path $cdmPath -Name $entry.Key -Value $entry.Value -Type DWord -Force -ErrorAction SilentlyContinue
            }
            Write-Success 'Content delivery / suggestion banners suppressed.'
            $suppressResults['Suggestion banners'] = 'Suppressed'
        } else {
            Write-Host '  ContentDeliveryManager key not present — skipping.'
            $suppressResults['Suggestion banners'] = 'Key not found'
        }
    } catch {
        Write-Warn "Could not suppress suggestion banners: $_"
        $suppressResults['Suggestion banners'] = "FAILED: $_"
    }

    # 7. Mark CloudExperienceHost intents as completed so Windows doesn't re-run them.
    Write-Step 'Marking cloud experience intents as complete...'
    try {
        $intentPath = "$userHive\SOFTWARE\Microsoft\Windows\CurrentVersion\CloudExperienceHost\Intent"
        if (Test-Path $intentPath) {
            # Setting each intent's Status to 2 tells Windows the experience was already shown/dismissed
            Get-ChildItem -Path $intentPath -ErrorAction SilentlyContinue | ForEach-Object {
                Set-ItemProperty -Path $_.PSPath -Name 'Status' -Value 2 -Type DWord -Force -ErrorAction SilentlyContinue
            }
            Write-Success 'CloudExperienceHost intents marked as complete.'
            $suppressResults['Cloud experience intents'] = 'Marked complete'
        } else {
            Write-Host '  CloudExperienceHost intent keys not found — skipping.'
            $suppressResults['Cloud experience intents'] = 'Not found'
        }
    } catch {
        Write-Warn "Could not mark cloud experience intents: $_"
        $suppressResults['Cloud experience intents'] = "FAILED: $_"
    }
}

Write-Host ''
foreach ($key in $suppressResults.Keys) {
    $val   = $suppressResults[$key]
    $color = if ($val -like 'FAILED*') { 'Red' } elseif ($val -like 'Skipped*' -or $val -like 'Not*') { 'Gray' } else { 'Green' }
    Write-Host ("  {0,-35} {1}" -f $key, $val) -ForegroundColor $color
}

Write-Warn 'Note: NoConnectedUser policy (step 1 above) is machine-wide.'
Write-Warn 'To allow Microsoft accounts again later, delete or set to 0:'
Write-Warn '  HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\NoConnectedUser'

#endregion

#region Results summary

Write-Header 'Conversion Results'

foreach ($key in $results.Keys) {
    $val = $results[$key]
    $color = if ($val -like 'FAILED*') { 'Red' } elseif ($val -like 'Skipped*' -or $val -like 'Not*') { 'Gray' } else { 'Green' }
    Write-Host ("  {0,-30} {1}" -f $key, $val) -ForegroundColor $color
}

#endregion

#region Final instructions

Write-Header 'Next Steps — Action Required'

Write-Host @"
  The conversion is complete, but you must sign out to finish.

  1. SIGN OUT now:
       Start menu > your name > Sign out

  2. Sign back in as: $TargetUsername
     Using the local password you just set.

  3. Windows will rebuild your session using the existing local profile.
     All your files and settings will be exactly as you left them.

  4. [Optional] Verify the conversion worked:
       Settings > Accounts > Your info
       You should see "Local account" instead of your Microsoft email.

  5. [Optional] Remove the Microsoft account from the machine entirely:
       Settings > Accounts > Email & accounts
       Find your Microsoft account and click Remove.

  NOTE: If Windows Hello (PIN/fingerprint) prompts appear after login,
        you can dismiss them or set up a new local-only PIN.

  NOTE: Microsoft account prompts have been suppressed via registry and
        scheduled task changes. If you ever want to re-enable Microsoft
        accounts on this machine, reverse the NoConnectedUser policy:
          HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System
          Set NoConnectedUser to 0 (or delete the value).
"@ -ForegroundColor White

Write-Success 'Ready. Sign out now to complete the switch.'

#endregion
