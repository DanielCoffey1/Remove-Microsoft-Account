# Convert-ToLocalAccount

A PowerShell script that converts a Microsoft-account-linked Windows profile to a local account — in-place, the same way Windows Settings does it natively.

Built as a safeguard for the day Microsoft decides to remove the "Sign in with a local account instead" option from Windows Settings.

---

## Why This Exists

Microsoft has been progressively pushing users toward mandatory Microsoft accounts in Windows 10 and 11, and has already removed the local account option from certain setup flows. This script exists so that the conversion is always possible regardless of what Microsoft removes from the Settings UI in future Windows updates.

---

## What It Does

The script performs a **true in-place conversion** — your existing profile, files, app data, and settings are completely untouched. Only the authentication link is changed.

| Step | Action |
|------|--------|
| 1 | Sets a local password on your existing Windows account |
| 2 | Optionally renames the account (Microsoft accounts often have a truncated email as the username) |
| 3 | Removes the Microsoft account link from the Windows IdentityStore registry cache |
| 4 | Clears Windows Hello credentials (PIN, fingerprint, facial recognition) tied to the Microsoft account |
| 5 | Removes cached Microsoft account OAuth tokens from Windows Credential Manager |
| 6 | Suppresses Windows prompts that try to re-link a Microsoft account after future updates |

Everything in `C:\Users\<YourName>` stays exactly where it is. Same profile folder, same SID, no data moved.

---

## What It Does NOT Do

- **Does not affect Microsoft app sign-ins.** You can still sign into the Xbox app, Office, OneDrive, Edge, or any other Microsoft application with your Microsoft account. The conversion only affects the OS-level account link, not individual app authentication.
- **Does not delete your Microsoft account.** Your Microsoft account itself is unaffected — you can still use it anywhere.
- **Does not move or copy files.** Everything stays in your existing profile.
- **Does not work on Azure AD / work or school accounts.** This script targets personal Microsoft accounts (MSA) only. Domain-joined or Entra ID enrolled machines are out of scope.

---

## Requirements

- Windows 10 or Windows 11
- Must be run as **Administrator**
- PowerShell 5.1 or later (included with Windows 10/11)
- The account being converted must exist as a local SAM account (all Microsoft-linked accounts qualify)

---

## How to Run

### Option A — Double-click (recommended for most users)

1. Download both files and keep them in the **same folder**:
   - `Convert-ToLocalAccount.ps1`
   - `Run-ConvertToLocalAccount.bat`
2. Double-click `Run-ConvertToLocalAccount.bat`
3. When the UAC prompt appears, click **Yes**
4. Follow the on-screen prompts

The `.bat` file automatically requests administrator privileges via UAC, so you do not need to right-click anything.

### Option B — PowerShell directly

Open PowerShell as Administrator and run:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\Convert-ToLocalAccount.ps1
```

### Option C — Convert a different user's account

If you are an administrator converting another user's account (that user must be signed in):

```powershell
.\Convert-ToLocalAccount.ps1 -TargetUsername "OtherUsername"
```

---

## Walkthrough

When you run the script, it will:

1. **Detect your account** — displays the current username, SID, and whether a Microsoft account link is detected. If it finds your linked Microsoft email address, it will show it.

2. **Ask for a new username** — press Enter to keep your current username, or type a new one. Useful if your current username is something like `john.` (truncated from an email address).

3. **Ask for a local password** — enter and confirm a new password. This will be your Windows sign-in password going forward.

4. **Show a summary** — confirms what will happen before making any changes. You can cancel here with no effect.

5. **Run all 6 steps** — each step reports success, failure, or skipped with a clear status.

6. **Print next steps** — tells you exactly what to do after the script finishes (sign out and back in).

---

## After the Script

1. **Sign out** — Start menu > your name > Sign out
2. **Sign back in** using the local password you set
3. Windows will load your existing profile — everything will be exactly as you left it
4. To verify it worked: **Settings > Accounts > Your info** — you should see "Local account"

---

## Prompt Suppression Details

Step 6 applies several changes to prevent Windows from nagging you to reconnect a Microsoft account after future updates:

| What is suppressed | Registry / System change | Scope |
|---|---|---|
| Adding new Microsoft accounts to this machine | `NoConnectedUser = 1` in System Policies | Machine-wide |
| Microsoft email shown on the sign-in screen | `BlockUserFromShowingAccountDetailsOnSignin = 1` | Machine-wide |
| OOBE privacy/account setup screen after feature updates | `DisablePrivacyExperienceOnOOBEBoot = 1` | Machine-wide |
| "Let's finish setting up your PC" cards | `ScoobeSystemSettingEnabled = 0` | Per-user |
| "Did you know you can sign in with Microsoft?" banners | ContentDeliveryManager values | Per-user |
| CloudExperienceHost scheduled task | Task disabled | Machine-wide |
| Cloud experience re-run after updates | Intent Status marked as complete | Per-user |

### Re-enabling Microsoft accounts later

The `NoConnectedUser` policy is machine-wide. If you ever want to allow Microsoft account connections again on this machine, open Registry Editor (`regedit`) and navigate to:

```
HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System
```

Set `NoConnectedUser` to `0`, or delete the value entirely.

---

## Troubleshooting

**"No local account named X found"**
The username you provided doesn't match any account on this machine. Check the exact username in `Control Panel > User Accounts` or by running `Get-LocalUser` in PowerShell.

**"No Microsoft account link detected"**
The IdentityStore cache entry wasn't found for your account. This can happen if Windows stored the link differently, or if the account was previously partially converted. The script will ask if you want to continue anyway — doing so is safe and will still set a local password and clear credentials.

**NGC clear step fails or is partial**
This is non-fatal. The NGC folder contains Windows Hello keys and requires taking ownership to delete. If it fails, you may be prompted to set up a PIN after your next login — you can dismiss that prompt or set up a new local-only PIN.

**Credential Manager step removes nothing**
This is fine. It means there were no cached Microsoft account tokens in Credential Manager for the current user session. The conversion will still work.

**Per-user prompt suppression shows "Skipped (hive not loaded)"**
This happens when converting another user's account while that user is not currently signed in. The machine-wide HKLM policies still apply. The per-user suppression keys can be applied manually after that user signs in once.

**Windows still shows a Microsoft account sign-in option after restart**
Sign out and back in (not just lock/unlock). The profile session must be fully rebuilt for all changes to take effect.

---

## Files

```
├── Convert-ToLocalAccount.ps1   # Main conversion script
├── Run-ConvertToLocalAccount.bat  # Double-click launcher with auto UAC elevation
└── README.md                    # This file
```

---

## Compatibility

| Windows Version | Status |
|---|---|
| Windows 11 (all versions) | Supported |
| Windows 10 (all versions) | Supported |
| Windows Server | Untested |
| Azure AD / Entra ID joined | Not supported |
| Work or school accounts | Not supported |

---

## Disclaimer

This script modifies the Windows registry and system credential store. While every change it makes is targeted and reversible, you should:

- Ensure you remember the local password you set before signing out
- Have another administrator account available on the machine as a fallback, in case of issues
- Not run this on machines enrolled in a corporate MDM or domain environment

The authors are not responsible for lockouts resulting from forgotten passwords or incompatible system configurations.

---

## License

MIT — do whatever you want with it.
