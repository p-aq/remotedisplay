; Windows installer for Remote Display MC (Inno Setup 6).
; Invoked by tools/release-windows.ps1 passing /DAppVersion=x.y.z /DSourceDir=<Release> /DOutDir=<out>
#ifndef AppVersion
  #define AppVersion "1.0.16-paq.1"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\client\build\windows\x64\runner\Release"
#endif
#ifndef OutDir
  #define OutDir "..\out"
#endif

[Setup]
; Its own AppId, not the original Remote Display's, so the two install side by side and
; neither installer upgrades over the other (decision 0036).
AppId={{3EA1301D-56B0-42D6-BCA3-F12E1804D9D3}
AppName=Remote Display MC
AppVersion={#AppVersion}
AppVerName=Remote Display MC {#AppVersion}
AppPublisher=p-aq
AppPublisherURL=https://github.com/p-aq/remotedisplay
DefaultDirName={autopf}\Remote Display MC
DefaultGroupName=Remote Display MC
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\rdmc.exe
OutputDir={#OutDir}
OutputBaseFilename=RDMC-Setup-{#AppVersion}
SetupIconFile=..\..\client\windows\runner\resources\app_icon.ico
LicenseFile=..\..\LICENSE
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
CloseApplications=yes

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Remote Display MC"; Filename: "{app}\rdmc.exe"
Name: "{autodesktop}\Remote Display MC"; Filename: "{app}\rdmc.exe"; Tasks: desktopicon

[Registry]
; rdmc:// deep links (the engine's get_uri_prefix(), decision 0036).
Root: HKA; Subkey: "Software\Classes\rdmc"; ValueType: string; ValueName: ""; ValueData: "URL:Remote Display MC"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\rdmc"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\rdmc\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\rdmc.exe,0"
Root: HKA; Subkey: "Software\Classes\rdmc\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\rdmc.exe"" ""%1"""

[Run]
Filename: "{app}\rdmc.exe"; Description: "{cm:LaunchProgram,Remote Display MC}"; Flags: nowait postinstall skipifsilent
