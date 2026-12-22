; Skydive RE Windows x64 graphical installer (Inno Setup 6 wizard; not a CLI/silent installer)
; Build after `dotnet publish ... -o publish/windows-x64`:
;   ISCC.exe /DAppVersion=0.5.0 windows\installer\SkydiveRE.iss
; User data lives in %APPDATA%\SkydiveRE and %LOCALAPPDATA%\SkydiveRE and is
; intentionally NOT touched by the installer or uninstaller.

#ifndef AppVersion
  #define AppVersion "0.5.0"
#endif

#define AppName "Skydive RE"
#define AppPublisher "Skydive RE contributors"
#define AppURL "https://github.com/Junkrat9527/skydive-re"
#define AppExeName "SkydiveRE.exe"

[Setup]
AppId={{B3C6F4D2-6A1E-4E8F-9C2D-7A5B1E3F4C6D}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
VersionInfoVersion={#AppVersion}.0
VersionInfoProductVersion={#AppVersion}
VersionInfoCompany={#AppPublisher}
VersionInfoDescription={#AppName} Windows x64 Setup
VersionInfoProductName={#AppName}
VersionInfoCopyright=Skydive RE contributors (MIT License)
DefaultDirName={autopf}\Skydive RE
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
LicenseFile=..\..\LICENSE
OutputDir=..\..\dist\windows
OutputBaseFilename=SkydiveRE-{#AppVersion}-Windows-x64-Setup
SetupIconFile=..\src\SkydiveRE.Windows\Assets\skydive.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName} {#AppVersion}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
MinVersion=10.0.19041

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Self-contained .NET 8 publish output (SkydiveRE.exe + runtime + native DLLs).
Source: "..\..\publish\windows-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"
Name: "{group}\{cm:UninstallProgram,{#AppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

; No [UninstallDelete]: settings/history/notes under %APPDATA%\SkydiveRE and
; %LOCALAPPDATA%\SkydiveRE must survive uninstall/reinstall.
