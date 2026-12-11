# Software management and exam mode: admin setup and limits

## One-time setup on each lab PC (Administrator, once)

Run `agent-windows\install-autostart.cmd` from an elevated prompt. It already registers the agent autostart and now also
runs `urdms-agent.jar --elevation on`, which creates the scheduled task **URDMS Elevated**:

* Runs as SYSTEM, on demand only (no trigger), and authenticated users may start it.
* The task carries no instructions. Its runner (`ElevatedRunner`) asks the server for the next job queued by an admin
  (`/api/agents/software/jobs/next`). A local student therefore cannot make SYSTEM run anything the server didn't queue.
* Used for: `install_app`, `install_package`, `uninstall_app`, `batch_uninstall`, `exam_system_apply`, `exam_system_restore`.

Check it with `agent-windows\admin-selftest.cmd` (Administrator prompt). It registers the task, applies a harmless exam
lock, verifies hosts / browser policies / Windows policies, restores everything and verifies nothing is left behind.

Without this setup, installs/uninstalls that need admin fail with a clear hint (exit 1603 / 740 / "not claimed within 120 s").
Per-user (HKCU) apps and launches work without it.

## Software

* Install any winget ID (search in the console), or upload an `.exe`/`.msi` with silent arguments (server stores it, the
  agent downloads it, checks SHA-256, runs it silently). Defaults: MSI `/qn /norestart`, Inno `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-`,
  NSIS `/S`, InstallShield `/s /v"/qn"`; the admin can override. Install and upload are admin-only and audited.
* winget: `--scope machine` first, retried without scope when "no applicable installer"; source agreements are accepted
  non-interactively; installer 30 min timeout; "already installed" counts as success.
* Uninstall runs the quiet uninstall string, waits up to 60 s for the registry entry to disappear and removes leftover
  desktop/Start-menu shortcuts. Icons are 32 px PNGs cached on the agent and server.

## Exam mode

Console: **Exam mode** (operators and admins). Choose PCs or a lab, allowed apps, sites, tab limit, timer, notice.

Machine-wide part (elevated runner): hosts block (`# URDMS-EXAM-BEGIN/END`), firewall rules named `URDMS-EXAM`, Chrome/Edge/Firefox
policies in HKLM, Windows policies (Task Manager, Run box, etc.). Everything is recorded in `ProgramData\URDMS\exam\system.json`
(read-only for users) and is restored on end, and by the runner itself if the exam time has passed while the server was unreachable.

User part (agent in the student session): kiosk foreground/maximised, kills non-allowed processes, hides the taskbar,
low-level keyboard hook (Win, Alt+Tab, Alt+F4, Ctrl+Esc, Ctrl+Shift+Esc, new-tab keys over the limit), tab counting through UI Automation,
shutdown cancel, banner and notice, network-loss detection. The lock resumes after reboot until the admin ends the exam;
violations are queued and retried when offline.

## What cannot be enforced without extra setup

* **Ctrl+Alt+Del** screen (Lock / Sign out / Switch user / power button): not interceptable from user mode. Policies remove
  Task Manager and Change password; sign-out and power remain. Use Assigned Access / Shell Launcher for a true kiosk.
* **Assigned Access / Shell Launcher** need Windows Enterprise/Education; not used here.
* **Shutdown from the sign-in screen** or the physical power button cannot be cancelled; the lock comes back after reboot and a
  PC_RESTARTED violation is reported.
* **A student with admin rights** or who can kill the agent process under the same account can defeat the user-side lock;
  the hosts/firewall/policy half survives and the agent restart is reported (AGENT_KILLED). Students should be standard users.
* **Firewall by IP** for AI sites is approximate (shared CDNs); hosts + browser policies are the main block. DNS-over-HTTPS in
  an unmanaged browser can bypass hosts; the browser policies and title-based tab closing cover Chrome/Edge/Firefox.
* Per-user policies (HKCU) can be denied by Group Policy; machine policies are used when elevated.
* Chrome/Edge policy reads need the browser restarted if it was already running.
