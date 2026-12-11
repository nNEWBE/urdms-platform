; URDMS Windows installer (console + bundled agent with its own Java runtime).
; Build:  build-installer.cmd   (needs Inno Setup 6: winget install JRSoftware.InnoSetup)
; Packs build\windows\x64\runner\Release into one LZMA2-compressed setup .exe for the website.

#define AppName "URDMS"
#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif
#define AppExe "urdms_controller.exe"
#define Release "..\build\windows\x64\runner\Release"

[Setup]
AppId={{6C1F7A52-3B8E-4F0D-9A64-2F1D9C0B7E31}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=URDMS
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
Filename: "powershell.exe"; Parameters: "-NoProfile -Command ""Get-Process | Where-Object {{ $_.Path -like '{app}\*' } | Stop-Process -Force"""; Flags: runhidden waituntilterminated; RunOnceId: "StopAgent"

[Code]
function AgentIsPaired: Boolean;
begin
  Result := FileExists(ExpandConstant('{commonappdata}\URDMS\agent.properties'))
         or FileExists(ExpandConstant('{userappdata}\URDMS\agent.properties'));
end;

function PromptUninstallPassword(var Entered: String): Boolean;
var
  Form: TSetupForm;
  Lbl: TNewStaticText;
  Edit: TNewEdit;
  OkBtn, CancelBtn: TNewButton;
begin
  Result := False;
  Form := CreateCustomForm(ScaleX(380), ScaleY(148), False, True);
  try
    Form.Caption := 'URDMS - Administrator Password Required';
    Form.Position := poScreenCenter;

    Lbl := TNewStaticText.Create(Form);
    Lbl.Parent := Form;
    Lbl.Left := ScaleX(16);
    Lbl.Top := ScaleY(16);
    Lbl.Width := ScaleX(348);
    Lbl.WordWrap := True;
    Lbl.Caption := 'Enter the administrator uninstall password set for this PC:';

    Edit := TNewEdit.Create(Form);
    Edit.Parent := Form;
    Edit.Left := ScaleX(16);
    Edit.Top := ScaleY(50);
    Edit.Width := ScaleX(348);
    Edit.PasswordChar := '*';

    OkBtn := TNewButton.Create(Form);
    OkBtn.Parent := Form;
    OkBtn.Left := ScaleX(198);
    OkBtn.Top := ScaleY(96);
    OkBtn.Width := ScaleX(80);
    OkBtn.Height := ScaleY(26);
    OkBtn.Caption := 'Uninstall';
    OkBtn.ModalResult := mrOk;
    OkBtn.Default := True;

    CancelBtn := TNewButton.Create(Form);
    CancelBtn.Parent := Form;
    CancelBtn.Left := ScaleX(284);
    CancelBtn.Top := ScaleY(96);
    CancelBtn.Width := ScaleX(80);
    CancelBtn.Height := ScaleY(26);
    CancelBtn.Caption := 'Cancel';
    CancelBtn.ModalResult := mrCancel;
    CancelBtn.Cancel := True;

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
  JavaExe, AgentJar, PwFile, Pwd: String;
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

  for Attempts := 1 to 5 do
  begin
    Pwd := '';
    if not PromptUninstallPassword(Pwd) then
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
