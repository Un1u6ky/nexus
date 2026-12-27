; Nexus for Windows installer (Inno Setup 6). Scripts\build-installer.ps1 compiles it; do not run ISCC on it
; directly, since it passes the version, the built exe, and the output folder:
;   /DVersion=1.0.0 /DAppExe=...\dist\Nexus-1.0.0-Portable.exe /DOutputDir=...\dist
;
; It installs the same single Nexus.App.exe as the portable build, for the current user only, into
; %LOCALAPPDATA%\Programs\Nexus: Nexus keeps all it registers (autostart, notifications, the Explorer
; menu) under HKCU, so no administrator password is needed. Nexus Display, the display driver, is still
; installed from the app itself and asks for the administrator password there.

#ifndef Version
  #error Pass /DVersion=<version>: run Scripts\build-installer.ps1.
#endif
#ifndef AppExe
  #error Pass /DAppExe=<path to the portable exe>: run Scripts\build-installer.ps1.
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
AppId={{9D892627-6B11-4DB1-A619-E3F764EE4960}
AppName=Nexus
AppVersion={#Version}
AppVerName=Nexus {#Version}
AppPublisher=Nexus
AppPublisherURL=https://github.com/Un1u6ky/nexus
AppSupportURL=mailto:nexus_app_feedback@proton.me
VersionInfoVersion={#Version}
DefaultDirName={autopf}\Nexus
DefaultGroupName=Nexus
DisableProgramGroupPage=yes
DisableDirPage=auto
; Per user: {autopf} is %LOCALAPPDATA%\Programs, and no UAC prompt shows.
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 11, as TargetPlatformMinVersion of Nexus.App.
MinVersion=10.0.22000
WizardStyle=modern
SetupIconFile=..\src\Nexus.App\Assets\Nexus.ico
UninstallDisplayIcon={app}\Nexus.App.exe
UninstallDisplayName=Nexus
OutputDir={#OutputDir}
OutputBaseFilename=Nexus-{#Version}-Setup
; The exe inside is already compressed, so a stronger setting gains little.
Compression=lzma2
SolidCompression=yes
; An update closes the Nexus running from this folder itself (PrepareToInstall) and starts it again in the
; tray afterwards. The Restart Manager stays off: it looks for running apps before PrepareToInstall, closes
; Nexus only by force after a 30-second wait, and restarts only apps that registered for it, which Nexus does not.
CloseApplications=no
ShowLanguageDialog=auto

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.LaunchNexus=Start Nexus
ru.LaunchNexus=Запустить Nexus
en.StoppingNexus=Closing Nexus…
ru.StoppingNexus=Закрываем Nexus…

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#AppExe}"; DestDir: "{app}"; DestName: "Nexus.App.exe"; Flags: ignoreversion

[Icons]
; The same app id as Nexus's notifications (ToastRegistration.AppId), so Start groups them with the app.
Name: "{autoprograms}\Nexus"; Filename: "{app}\Nexus.App.exe"; AppUserModelID: "Nexus.App"
Name: "{autodesktop}\Nexus"; Filename: "{app}\Nexus.App.exe"; AppUserModelID: "Nexus.App"; Tasks: desktopicon

[Run]
Filename: "{app}\Nexus.App.exe"; Parameters: "--tray"; Flags: nowait; Check: RestartAfterUpdate
Filename: "{app}\Nexus.App.exe"; Description: "{cm:LaunchNexus}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; Only the Nexus from this folder: a portable Nexus.App.exe elsewhere keeps running.
Filename: "powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ""Get-Process Nexus.App -ErrorAction SilentlyContinue | Where-Object {{ $_.Path -and $_.Path.StartsWith('{app}\', [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force; Start-Sleep -Seconds 1"""; StatusMsg: "{cm:StoppingNexus}"; Flags: runhidden waituntilterminated; RunOnceId: "StopNexus"
; The same list as Settings › Uninstall Nexus (Nexus.Uninstall): autostart, notifications, the Explorer menu, Nexus
; Camera's registration, and the Nexus Display driver after one administrator prompt when it is installed. The data
; folder and the device key stay, so a reinstall keeps its pairings; the button in Settings removes them too.
Filename: "{app}\Nexus.App.exe"; Parameters: "--uninstall-cleanup"; Flags: waituntilterminated; RunOnceId: "Cleanup"
; The Explorer menu package Nexus registered from its files. A portable Nexus registers it again when it starts.
Filename: "powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ""Get-AppxPackage -Name Nexus.ContextMenu | Remove-AppxPackage -ErrorAction SilentlyContinue"""; Flags: runhidden waituntilterminated; RunOnceId: "RemoveMenu"
Filename: "powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ""Get-AppxPackage -Name Nexus.PhoneHeadset | Remove-AppxPackage -ErrorAction SilentlyContinue"""; Flags: runhidden waituntilterminated; RunOnceId: "RemovePhoneHeadset"

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';

var
  NexusWasRunning: Boolean;

// Closes the Nexus that runs from this folder before its exe is replaced. The script exits 0 when it closed one.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Result := '';
  NexusWasRunning := Exec('powershell.exe',
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$p = Get-Process Nexus.App -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith(''' +
    ExpandConstant('{app}') + '\'', [StringComparison]::OrdinalIgnoreCase) }; if ($p) { $p | Stop-Process -Force; $p | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue; exit 0 } else { exit 1 }"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode) and (ResultCode = 0);
end;

// A silent update brings a Nexus that was running back into the tray; an install with the wizard has its
// own Start Nexus box.
function RestartAfterUpdate: Boolean;
begin
  Result := NexusWasRunning and WizardSilent;
end;

// What Nexus wrote under HKCU for this copy, in case Nexus.App.exe --uninstall-cleanup above could not run:
// autostart, the notification app id and its click handler, and the classic Explorer menu used when the menu
// package could not be registered. The keys are those of Nexus.Uninstall's list (UninstallPlan.cs; its test checks them).
// Settings and the device key in %LOCALAPPDATA%\Nexus stay, as with the portable exe.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: string;
begin
  if CurUninstallStep <> usPostUninstall then
    exit;
  if RegQueryStringValue(HKCU, RunKey, 'Nexus', Command) and (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Command)) > 0) then
    RegDeleteValue(HKCU, RunKey, 'Nexus');
  if RegQueryStringValue(HKCU, 'Software\Classes\CLSID\{6E1A4B3C-2F7D-4C59-9B8E-5D0C3A7F1E24}\LocalServer32', '', Command) and (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Command)) > 0) then
  begin
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\CLSID\{6E1A4B3C-2F7D-4C59-9B8E-5D0C3A7F1E24}');
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\AppUserModelId\Nexus.App');
  end;
  if RegQueryStringValue(HKCU, 'Software\Classes\*\shell\Nexus\command', '', Command) and (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Command)) > 0) then
  begin
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\*\shell\Nexus');
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\Nexus');
  end;
end;
