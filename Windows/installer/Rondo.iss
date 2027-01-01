#define AppName "Rondo Blood Preview"
#ifndef Payload
  #error "Supply an audited Payload directory"
#endif

[Setup]
AppId={{37F78654-CE93-4D9C-AC0F-206A350E0176}
AppName={#AppName}
AppVersion=0.1.6
AppPublisher=Kirill Stepanchuk
AppPublisherURL=https://github.com/kstepanchuk/Rondo
DefaultDirName={localappdata}\Programs\Rondo Blood Preview
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
CloseApplications=no
RestartApplications=no
DisableWelcomePage=no
WizardStyle=modern dark includetitlebar
WizardImageFile=wizard.png
WizardSmallImageFile=wizard-small.png
WizardImageBackColor=$151212
SetupIconFile=..\Rondo.ico
UninstallDisplayIcon={app}\Rondo.exe
UninstallDisplayName={#AppName}
Compression=lzma2/ultra64
SolidCompression=yes
OutputBaseFilename=Rondo-Blood-0.1.6-preview-win-x64-Setup
InfoBeforeFile=before.txt
LicenseFile={#Payload}\LICENSE
VersionInfoVersion=0.1.6.0
VersionInfoDescription=Rondo Blood Preview installer
VersionInfoProductName=Rondo
VersionInfoCompany=Kirill Stepanchuk

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"; InfoBeforeFile: "before-ru.txt"

[CustomMessages]
english.Help=Engine and setup guide
russian.Help=Инструкция и дополнительные движки
english.Launch=Launch Rondo (tray)
russian.Launch=Запустить Rondo (в трее)
english.RuntimeMissing=Microsoft Visual C++ x64 runtime was not detected. Rondo's Blood conversions require it. Open the official Microsoft download page from the guide and install the redistributable yourself. Other built-in functions remain available.
russian.RuntimeMissing=Не найдена библиотека Microsoft Visual C++ x64. Для конвертаций Blood она обязательна. Откройте официальную страницу Microsoft через инструкцию и установите компонент самостоятельно. Остальные встроенные функции доступны.
english.PortableConflict=The selected folder contains another Rondo copy. Choose an empty folder or the existing installed Rondo Blood Preview directory.
russian.PortableConflict=В выбранной папке находится другая копия Rondo. Выберите пустую папку или папку уже установленного Rondo Blood Preview.

[Files]
Source: "{#Payload}\Rondo.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\Rondo.exe.config"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\rondo-blood-core.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\LICENSE-Sweetch.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\LICENSE-InnoSetup.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\LICENSE-Blood.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\THIRD-PARTY-NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\THIRD-PARTY-NOTICES-Blood.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\UNICODE-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\package.lock"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\Engine-Setup.html"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\bundle-tools.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\rondo-preview.install"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\BUILD-MANIFEST.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Rondo"; Filename: "{app}\Rondo.exe"; WorkingDir: "{app}"
Name: "{group}\{cm:Help}"; Filename: "{app}\Engine-Setup.html"
Name: "{group}\Uninstall"; Filename: "{uninstallexe}"

[Run]
Filename: "{app}\Engine-Setup.html"; Description: "{cm:Help}"; Flags: shellexec postinstall skipifsilent unchecked
Filename: "{app}\Rondo.exe"; Description: "{cm:Launch}"; Flags: nowait postinstall skipifsilent unchecked

[Code]
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\Rondo.exe')) and
     not FileExists(ExpandConstant('{app}\rondo-preview.install')) then
    Result := CustomMessage('PortableConflict');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and not WizardSilent and
     not FileExists(ExpandConstant('{sys}\vcruntime140.dll')) then
    MsgBox(CustomMessage('RuntimeMissing'), mbInformation, MB_OK);
end;
