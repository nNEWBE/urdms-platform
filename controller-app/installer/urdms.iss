; URDMS Windows installer (console + bundled agent with its own Java runtime).
; Build:  build-installer.cmd   (needs Inno Setup 6: winget install JRSoftware.InnoSetup)
; Packs build\windows\x64\runner\Release into one LZMA2-compressed setup .exe for the website.

#define AppName "URDMS"
#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif
#define AppExe "urdms_controller.exe"
#ifndef Release
#define Release "..\build\windows\x64\runner\Release"
#endif

[Setup]
AppId={{6C1F7A52-3B8E-4F0D-9A64-2F1D9C0B7E31}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=URDMS
AppPublisherURL=https://103-120-194-19.sslip.io/
AppSupportURL=https://103-120-194-19.sslip.io/
VersionInfoVersion={#AppVersion}.0
VersionInfoCompany=URDMS
VersionInfoDescription=URDMS Setup Installer
VersionInfoProductName=URDMS
VersionInfoProductVersion={#AppVersion}
VersionInfoCopyright=URDMS
#ifdef SignInstaller
SignTool=urdms
SignedUninstaller=yes
#endif
DefaultDirName={autopf}\URDMS
DefaultGroupName=URDMS
DisableProgramGroupPage=yes
; Requires administrator rights so the app installs under Program Files with tamper protection.
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build\installer
OutputBaseFilename=URDMS-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
WizardStyle=modern
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
; Close a running console/agent when upgrading in place.
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

; App folder keeps standard Program Files permissions (only SYSTEM/Administrators can modify).
; Auto-updates run through URDMS Watchdog (SYSTEM).

[Files]
Source: "{#Release}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\URDMS"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\URDMS"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
; Elevated (all-users) installs only: clear any saved Block rule for the bundled Java (left by a cancelled
; Windows Firewall prompt) and allow it inbound, so remote sessions never show the "Allow access" pop-up.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\agent\jre\bin\javaw.exe"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\agent\jre\bin\java.exe"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""URDMS Agent"" dir=in action=allow program=""{app}\agent\jre\bin\javaw.exe"" enable=yes profile=any"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""URDMS Agent"" dir=in action=allow program=""{app}\agent\jre\bin\java.exe"" enable=yes profile=any"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
; The console listens for the LAN server's beacon (UDP 47808) and receives remote screens on the LAN.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\{#AppExe}"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""URDMS Console"" dir=in action=allow program=""{app}\{#AppExe}"" enable=yes profile=any"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
; Register SYSTEM tasks for unattended installs, exam lock, and tamper-protection watchdog.
Filename: "{app}\agent\jre\bin\java.exe"; Parameters: "-jar ""{app}\agent\urdms-agent.jar"" --elevation on"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{app}\agent\jre\bin\java.exe"; Parameters: "-jar ""{app}\agent\urdms-agent.jar"" --watchdog on"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,URDMS}"; Flags: nowait postinstall skipifsilent
; In-app updates run this setup silently: bring the console back, and the agent too if this PC was paired.
Filename: "{app}\{#AppExe}"; Flags: nowait; Check: WizardSilent
Filename: "{app}\agent\jre\bin\javaw.exe"; Parameters: "--enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=""{commonappdata}\URDMS\tmp"" -jar ""{app}\agent\urdms-agent.jar"""; WorkingDir: "{app}\agent"; Flags: nowait runhidden; Check: AgentIsPaired

[UninstallRun]
; Remove SYSTEM watchdog + autostart first (only reached after InitializeUninstall verifies the admin password), then elevation.
Filename: "{app}\agent\jre\bin\java.exe"; Parameters: "-jar ""{app}\agent\urdms-agent.jar"" --watchdog off"; Flags: runhidden waituntilterminated; RunOnceId: "WatchdogOff"
Filename: "{app}\agent\jre\bin\java.exe"; Parameters: "-jar ""{app}\agent\urdms-agent.jar"" --elevation off"; Flags: runhidden waituntilterminated; RunOnceId: "ElevationOff"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\agent\jre\bin\javaw.exe"""; Flags: runhidden waituntilterminated; RunOnceId: "FwJavaw"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\agent\jre\bin\java.exe"""; Flags: runhidden waituntilterminated; RunOnceId: "FwJava"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\{#AppExe}"""; Flags: runhidden waituntilterminated; RunOnceId: "FwConsole"
Filename: "powershell.exe"; Parameters: "-NoProfile -Command ""Get-Process | Where-Object {{ $_.Path -like '{app}\*' } | Stop-Process -Force"""; Flags: runhidden waituntilterminated; RunOnceId: "StopAgent"

[Code]
function AgentIsPaired: Boolean;
begin
  Result := FileExists(ExpandConstant('{commonappdata}\URDMS\agent.properties'))
         or FileExists(ExpandConstant('{userappdata}\URDMS\agent.properties'));
end;

var
  PwOkBtnRef: TNewButton;
  PwEditRef: TNewEdit;
  PwShowBoxRef: TNewCheckBox;
  PwErrLblRef: TNewStaticText;

procedure OnShowPwdToggle(Sender: TObject);
begin
  if PwShowBoxRef.Checked then
    PwEditRef.PasswordChar := #0
  else
    PwEditRef.PasswordChar := '*';
end;

procedure OnPwdChange(Sender: TObject);
begin
  PwOkBtnRef.Enabled := Length(Trim(PwEditRef.Text)) > 0;
end;

function PromptUninstallPassword(var Entered: String; const ErrorMsg: String): Boolean;
var
  Form: TSetupForm;
  HeaderPanel, FooterSep: TPanel;
  TitleLbl, SubLbl, FieldLbl, ErrLbl: TNewStaticText;
  Edit: TNewEdit;
  ShowBox: TNewCheckBox;
  OkBtn, CancelBtn: TNewButton;
  Pad, W, Y, BtnW, CancelW: Integer;
begin
  Result := False;
  { CreateCustomForm already applies DPI scaling to its Width/Height arguments. }
  Form := CreateCustomForm(430, 232, False, False);
  try
    Form.Caption := 'URDMS — Administrator Password Required';
    Form.Position := poScreenCenter;

    Pad := ScaleX(20);
    W := Form.ClientWidth - (Pad * 2);

    HeaderPanel := TPanel.Create(Form);
    HeaderPanel.Parent := Form;
    HeaderPanel.Left := 0;
    HeaderPanel.Top := 0;
    HeaderPanel.Width := Form.ClientWidth;
    HeaderPanel.Height := ScaleY(74);
    HeaderPanel.BevelOuter := bvNone;
    HeaderPanel.Color := clWindow;

    TitleLbl := TNewStaticText.Create(Form);
    TitleLbl.Parent := HeaderPanel;
    TitleLbl.Left := Pad;
    TitleLbl.Top := ScaleY(14);
    TitleLbl.Width := W;
    TitleLbl.Font.Style := [fsBold];
    TitleLbl.Font.Size := 11;
    TitleLbl.Caption := 'Protected Application — Admin Verification';

    SubLbl := TNewStaticText.Create(Form);
    SubLbl.Parent := HeaderPanel;
    SubLbl.Left := Pad;
    SubLbl.Top := ScaleY(38);
    SubLbl.Width := W;
    SubLbl.WordWrap := True;
    SubLbl.Font.Color := clGrayText;
    SubLbl.Caption := 'Enter the administrator uninstall password configured for this PC to proceed.';

    Y := HeaderPanel.Top + HeaderPanel.Height + ScaleY(14);

    FieldLbl := TNewStaticText.Create(Form);
    FieldLbl.Parent := Form;
    FieldLbl.Left := Pad;
    FieldLbl.Top := Y;
    FieldLbl.Width := W;
    FieldLbl.Font.Style := [fsBold];
    FieldLbl.Caption := 'Administrator password';
    Y := Y + ScaleY(18);

    Edit := TNewEdit.Create(Form);
    Edit.Parent := Form;
    Edit.Left := Pad;
    Edit.Top := Y;
    Edit.Width := W;
    Edit.Height := ScaleY(24);
    Edit.PasswordChar := '*';
    Y := Y + Edit.Height + ScaleY(8);

    ShowBox := TNewCheckBox.Create(Form);
    ShowBox.Parent := Form;
    ShowBox.Left := Pad;
    ShowBox.Top := Y;
    ShowBox.Width := ScaleX(160);
    ShowBox.Height := ScaleY(18);
    ShowBox.Caption := 'Show password';
    PwEditRef := Edit;
    PwShowBoxRef := ShowBox;
    ShowBox.OnClick := @OnShowPwdToggle;
    Edit.OnChange := @OnPwdChange;
    Y := Y + ShowBox.Height + ScaleY(6);

    ErrLbl := TNewStaticText.Create(Form);
    ErrLbl.Parent := Form;
    ErrLbl.Left := Pad;
    ErrLbl.Top := Y;
    ErrLbl.Width := W;
    ErrLbl.Font.Color := $002222C8;
    ErrLbl.WordWrap := True;
    ErrLbl.Visible := ErrorMsg <> '';
    ErrLbl.Caption := ErrorMsg;
    PwErrLblRef := ErrLbl;
    if ErrorMsg <> '' then
      Y := Y + ScaleY(20)
    else
      Y := Y + ScaleY(12);

    FooterSep := TPanel.Create(Form);
    FooterSep.Parent := Form;
    FooterSep.Left := 0;
    FooterSep.Top := Y;
    FooterSep.Width := Form.ClientWidth;
    FooterSep.Height := 1;
    FooterSep.BevelOuter := bvNone;
    FooterSep.Color := clBtnShadow;
    Y := Y + ScaleY(12);

    BtnW := ScaleX(104);
    CancelW := ScaleX(88);

    CancelBtn := TNewButton.Create(Form);
    CancelBtn.Parent := Form;
    CancelBtn.Width := CancelW;
    CancelBtn.Height := ScaleY(28);
    CancelBtn.Left := Form.ClientWidth - Pad - CancelW;
    CancelBtn.Top := Y;
    CancelBtn.Caption := 'Cancel';
    CancelBtn.ModalResult := mrCancel;
    CancelBtn.Cancel := True;

    OkBtn := TNewButton.Create(Form);
    OkBtn.Parent := Form;
    OkBtn.Width := BtnW;
    OkBtn.Height := ScaleY(28);
    OkBtn.Left := CancelBtn.Left - ScaleX(8) - BtnW;
    OkBtn.Top := Y;
    OkBtn.Caption := 'Uninstall';
    OkBtn.ModalResult := mrOk;
    OkBtn.Default := True;
    OkBtn.Enabled := False;
    PwOkBtnRef := OkBtn;

    Form.ClientHeight := Y + CancelBtn.Height + ScaleY(16);
    Form.ActiveControl := Edit;
    if Form.ShowModal = mrOk then
    begin
      Entered := Edit.Text;
      Result := True;
    end;
  finally
    Form.Free;
  end;
end;

function InitializeUninstall(): Boolean;
var
  JavaExe, AgentJar, PwFile, Pwd, ErrMsg: String;
  Rc, Attempts: Integer;
begin
  Result := True;
  JavaExe := ExpandConstant('{app}\agent\jre\bin\java.exe');
  AgentJar := ExpandConstant('{app}\agent\urdms-agent.jar');
  if (not FileExists(JavaExe)) or (not FileExists(AgentJar)) then
    Exit;

  if not Exec(JavaExe, '-jar "' + AgentJar + '" --tamper-status', '', SW_HIDE, ewWaitUntilTerminated, Rc) then
    Exit;
  if Rc <> 10 then
    Exit;

  if UninstallSilent then
  begin
    MsgBox('Uninstall blocked: this PC is protected by an administrator uninstall password. Silent uninstall is not permitted.', mbError, MB_OK);
    Result := False;
    Exit;
  end;

  ErrMsg := '';
  for Attempts := 1 to 5 do
  begin
    Pwd := '';
    if not PromptUninstallPassword(Pwd, ErrMsg) then
    begin
      Result := False;
      Exit;
    end;
    PwFile := ExpandConstant('{tmp}\urdms-upw.tmp');
    Rc := 1;
    try
      SaveStringToFile(PwFile, Pwd + #13#10, False);
      Exec(ExpandConstant('{cmd}'),
           '/c ""' + JavaExe + '" -jar "' + AgentJar + '" --verify-password --password-stdin < "' + PwFile + '""',
           '', SW_HIDE, ewWaitUntilTerminated, Rc);
    finally
      DeleteFile(PwFile);
    end;
    if Rc = 0 then
    begin
      Result := True;
      Exit;
    end;
    if Rc = 2 then
    begin
      MsgBox('Too many wrong uninstall password attempts. Wait 10 minutes and try again.', mbError, MB_OK);
      Result := False;
      Exit;
    end;
    if Attempts < 5 then
      ErrMsg := 'Incorrect administrator password (' + IntToStr(5 - Attempts) + ' attempt(s) remaining).'
    else
      MsgBox('Incorrect administrator password. Uninstall blocked.', mbError, MB_OK);
  end;
  Result := False;
end;

{ Stop the console and the agent that run from the install folder, so every file can be replaced. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  rc: Integer;
begin
  Exec('powershell.exe', '-NoProfile -Command "Get-Process | Where-Object { $_.Path -like ''' + ExpandConstant('{app}') + '\*'' } | Stop-Process -Force"',
       '', SW_HIDE, ewWaitUntilTerminated, rc);
  Sleep(800);
  Result := '';
end;
