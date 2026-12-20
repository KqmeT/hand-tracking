; HandLink の Windows インストーラー（Inno Setup 6）
; GitHub Actions で dist\HandLink\（PyInstaller の onedir 出力）から HandLink-Setup.exe を作る
#ifndef AppVersion
  #define AppVersion "0.2.0"
#endif

[Setup]
AppId={{6F3C2A51-8B7E-4C1D-9E0A-4A1B2C3D4E5F}
AppName=HandLink
AppVersion={#AppVersion}
AppVerName=HandLink {#AppVersion}
AppPublisher=hand-tracking
AppPublisherURL=https://github.com/KqmeT/hand-tracking
DefaultDirName={autopf}\HandLink
DefaultGroupName=HandLink
DisableProgramGroupPage=yes
; 管理者権限なしでも入れられる（「すべてのユーザー」を選ぶと管理者権限で Program Files に入る）
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\Output
OutputBaseFilename=HandLink-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\HandLink.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"

[Tasks]
Name: "desktopicon"; Description: "デスクトップにアイコンを作る"; GroupDescription: "追加のアイコン:"
Name: "firewall"; Description: "Wi-Fi で受け取れるようにファイアウォールを許可する（UDP 9100 番）"; GroupDescription: "Wi-Fi 接続:"; Check: IsAdminInstallMode

[Files]
Source: "..\..\dist\HandLink\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\..\dist\usb_bridge.exe"; DestDir: "{app}\tools"; Flags: ignoreversion
Source: "..\..\dist\osc_monitor.exe"; DestDir: "{app}\tools"; Flags: ignoreversion

[Icons]
Name: "{group}\HandLink"; Filename: "{app}\HandLink.exe"
Name: "{group}\HandLink をアンインストール"; Filename: "{uninstallexe}"
Name: "{autodesktop}\HandLink"; Filename: "{app}\HandLink.exe"; Tasks: desktopicon

[Run]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""HandLink"" dir=in action=allow protocol=UDP localport=9100 program=""{app}\HandLink.exe"""; Flags: runhidden; Tasks: firewall
Filename: "https://apps.microsoft.com/detail/9np83lwlpz9k"; Description: "USB 接続用の「Apple Devices」アプリのページを開く（未インストールの場合）"; Flags: postinstall shellexec skipifsilent unchecked; Check: not HasAppleUsb
Filename: "https://github.com/gpsnmeajp/VirtualMotionTracker/releases"; Description: "SteamVR 用の Virtual Motion Tracker のダウンロードページを開く"; Flags: postinstall shellexec skipifsilent unchecked
Filename: "{app}\HandLink.exe"; Description: "HandLink を起動する"; Flags: postinstall nowait skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""HandLink"""; Flags: runhidden; RunOnceId: "fw"

[Code]
// iPhone の USB 通信には Apple Mobile Device Service（Apple Devices / iTunes に入っている）が必要
function HasAppleUsb: Boolean;
var
  ResultCode: Integer;
begin
  Result := Exec(ExpandConstant('{sys}\sc.exe'), 'query "Apple Mobile Device Service"', '', SW_HIDE, ewWaitUntilTerminated, ResultCode) and (ResultCode = 0);
end;
