; Windows installer for UOMPer (Inno Setup 6).
; Build the app first, then the installer:
;   flutter build windows --release
;   "%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe" /DAppVersion=3.9.0 windows\installer\uomper.iss
; Output: build\installer\UOMPer-v<version>-windows-setup.exe
;
; Installs per user (no admin prompt) into %LOCALAPPDATA%\Programs\UOMPer, adds
; a Start menu entry (so the app shows up in Windows search), an optional
; desktop icon and an uninstaller. The fixed AppId makes a newer setup
; upgrade the old install in place. User data lives in %APPDATA%\com.example\uom_per_app
; (older builds: Documents) and is
; never touched by install/uninstall.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#define ShortVersion Copy(AppVersion, 1, RPos(".", AppVersion) - 1)

[Setup]
AppId={{5A164A2D-C4D7-47B1-B7F4-DAB47E42E129}
AppName=UOMPer
AppVersion={#AppVersion}
AppPublisher=Tushar Dwarka
AppPublisherURL=https://uomper.pages.dev
AppSupportURL=https://github.com/TusharDwarka/UOMPerApp/issues
DefaultDirName={autopf}\UOMPer
DefaultGroupName=UOMPer
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\build\installer
OutputBaseFilename=UOMPer-v{#ShortVersion}-windows-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\uom_per_app.exe
UninstallDisplayName=UOMPer
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "*.lib,*.exp"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\UOMPer"; Filename: "{app}\uom_per_app.exe"
Name: "{autodesktop}\UOMPer"; Filename: "{app}\uom_per_app.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\uom_per_app.exe"; Description: "{cm:LaunchProgram,UOMPer}"; Flags: nowait postinstall skipifsilent
