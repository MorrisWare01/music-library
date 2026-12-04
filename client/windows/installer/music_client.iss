; Compile only through client/tool/build_windows_installer.py.
#ifndef AppVersion
  #error AppVersion is required
#endif
#ifndef BuildNumber
  #error BuildNumber is required
#endif
#ifndef BundleDir
  #error BundleDir is required
#endif
#ifndef OutputDir
  #error OutputDir is required
#endif

[Setup]
; Stable ID: preserve across upgrades. Never use a version-specific AppId.
AppId={{BA624549-019E-4CB5-88AE-4CA92BE2651C}
AppName=Music Library
AppPublisher=MorrisWare
AppVersion={#AppVersion}
AppVerName=Music Library {#AppVersion}
VersionInfoVersion={#AppVersion}.{#BuildNumber}
DefaultDirName={localappdata}\Programs\MusicLibrary
DefaultGroupName=Music Library
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=music-windows-x64-{#AppVersion}-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\music_client.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
CloseApplications=yes
CloseApplicationsFilter=music_client.exe
RestartApplications=no
SetupLogging=yes

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
; Includes Flutter assets, all plugins, mpv and app-local Visual C++ runtime.
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Music Library"; Filename: "{app}\music_client.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\Music Library"; Filename: "{app}\music_client.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\music_client.exe"; WorkingDir: "{app}"; Description: "Launch Music Library"; Flags: nowait postinstall skipifsilent

; Deliberately no AppData/Documents deletion or automatic launch on silent upgrade.
