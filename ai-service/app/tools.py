"""Typed, allow-listed tools that JARVIS may call.

Every tool calls the URDMS Core Server REST API *with the end user's own JWT*, so the
server enforces that user's role (VIEWER / OPERATOR / ADMIN) and writes the audit log.
The AI never touches an operating system directly.
"""
from __future__ import annotations

import difflib
import json
import os
from typing import Any, Callable

import httpx

SERVER = os.environ.get("URDMS_SERVER", "http://localhost:8080").rstrip("/")


class ServerError(Exception):
    pass


class Server:
    def __init__(self, token: str):
        self.client = httpx.Client(base_url=SERVER, timeout=150, headers={"Authorization": f"Bearer {token}"})

    def _check(self, r: httpx.Response) -> Any:
        if r.status_code >= 400:
            try:
                msg = r.json().get("message") or r.text
            except Exception:
                msg = r.text
            raise ServerError(f"{r.status_code}: {msg}")
        return r.json() if r.content else None

    def get(self, path: str) -> Any:
        return self._check(self.client.get(path))

    def post(self, path: str, body: dict | None = None) -> Any:
        return self._check(self.client.post(path, json=body or {}))

    def put(self, path: str, body: dict) -> Any:
        return self._check(self.client.put(path, json=body))

    def command(self, device_id: int, action: str, args: dict | None = None, wait: int = 60) -> dict:
        return self.post(f"/api/devices/{int(device_id)}/commands?wait={wait}", {"action": action, "args": args or {}})


# ---------------------------------------------------------------- helpers

def _label(d: dict) -> str:
    n = d.get("name") or d.get("hostname") or f"device {d.get('id')}"
    if d.get("seatRow") and d.get("seatCol"):
        n += f" (row {d['seatRow']} seat {d['seatCol']})"
    return n


def _summary(d: dict) -> dict:
    ram = None
    if d.get("ramUsed") and d.get("ramTotal"):
        ram = round(d["ramUsed"] / d["ramTotal"] * 100)
    out = {
        "id": d["id"], "name": _label(d), "lab": d.get("lab"), "online": d.get("online"),
        "platform": d.get("platform"), "cpuPercent": d.get("cpu"), "ramPercent": ram,
        "foregroundApp": d.get("foregroundApp"),
        "windowTitle": (d.get("foregroundTitle") or "")[:80] or None, "alert": d.get("alert"),
        "ip": d.get("ip"), "os": d.get("os"),
    }
    if d.get("platform") == "android":
        out["batteryLevel"] = d.get("batteryLevel")
        out["networkType"] = d.get("networkType")
        out["managementMode"] = d.get("managementMode")
        out["telemetryMode"] = d.get("telemetryMode")
    return out


def _result(r: dict) -> dict:
    out = r.get("output")
    if isinstance(out, str) and len(out) > 3000:
        out = out[:3000] + "..."
    return {"status": r.get("status"), "output": out}


# ---------------------------------------------------------------- tool implementations

def list_devices(s: Server, lab: str | None = None, only_online: bool = False) -> Any:
    devs = [_summary(d) for d in s.get("/api/devices")]
    if lab:
        devs = [d for d in devs if (d.get("lab") or "").lower() == lab.lower()]
    if only_online:
        devs = [d for d in devs if d["online"]]
    return devs


def find_device_by_seat(s: Server, row: int, seat: int, lab: str | None = None) -> Any:
    for d in s.get("/api/devices"):
        if d.get("seatRow") == int(row) and d.get("seatCol") == int(seat) and (not lab or (d.get("lab") or "").lower() == lab.lower()):
            return _summary(d)
    return {"error": f"No device registered at row {row} seat {seat}"}


def get_device(s: Server, device_id: int) -> Any:
    return _summary(s.get(f"/api/devices/{int(device_id)}"))


def lock_device(s: Server, device_id: int) -> Any:
    return _result(s.command(device_id, "lock"))


def send_message(s: Server, device_id: int, text: str) -> Any:
    return _result(s.command(device_id, "message", {"text": text, "from": "JARVIS"}))


def list_installed_apps(s: Server, device_id: int, name_filter: str | None = None) -> Any:
    r = s.command(device_id, "list_apps", wait=90)
    if r.get("status") != "OK":
        return _result(r)
    apps = json.loads(r["output"])
    if name_filter:
        apps = [a for a in apps if name_filter.lower() in (a.get("name") or "").lower()]
    return [{"name": a["name"], "version": a.get("version"), "publisher": a.get("publisher")} for a in apps[:150]]


def list_processes(s: Server, device_id: int) -> Any:
    r = s.command(device_id, "list_processes", {"limit": 40})
    return json.loads(r["output"]) if r.get("status") == "OK" else _result(r)


def get_catalog(s: Server) -> Any:
    return [{"id": c["id"], "name": c["name"], "category": c.get("category")} for c in s.get("/api/catalog")]


def list_requests(s: Server, status: str | None = None) -> Any:
    q = f"?status={status.upper()}" if status else ""
    return [{k: r.get(k) for k in ("id", "deviceId", "deviceName", "studentId", "software", "requestType", "reason", "status", "reply", "createdAt")}
            for r in s.get(f"/api/requests{q}")[:50]]


def get_summary(s: Server) -> Any:
    return s.get("/api/reports/summary")


# ----- risky tools (executed only after human confirmation)

def close_app(s: Server, device_id: int, process_name: str) -> Any:
    return _result(s.command(device_id, "kill_process", {"name": process_name}))


def restart_device(s: Server, device_id: int) -> Any:
    return _result(s.command(device_id, "restart", {"delaySeconds": 30}))


def shutdown_device(s: Server, device_id: int) -> Any:
    return _result(s.command(device_id, "shutdown", {"delaySeconds": 30}))


def install_software(s: Server, device_id: int, software_name: str) -> Any:
    catalog = s.get("/api/catalog")
    names = {c["name"].lower(): c for c in catalog}
    match = difflib.get_close_matches(software_name.lower(), list(names), n=1, cutoff=0.3)
    item = names[match[0]] if match else next((c for c in catalog if software_name.lower() in c["name"].lower()), None)
    if not item:
        return {"error": f"'{software_name}' is not in the approved catalog", "catalog": [c["name"] for c in catalog]}
    return _result(s.command(device_id, "install_app", {"catalogId": item["id"]}, wait=120)) | {"installed": item["name"]}


def uninstall_software(s: Server, device_id: int, app_name: str) -> Any:
    r = s.command(device_id, "list_apps", wait=90)
    if r.get("status") != "OK":
        return _result(r)
    apps = json.loads(r["output"])
    cands = [a for a in apps if app_name.lower() in (a.get("name") or "").lower()]
    if not cands:
        return {"error": f"No installed app matching '{app_name}'"}
    if len(cands) > 1:
        return {"error": "Several apps match; be more specific", "matches": [a["name"] for a in cands[:10]]}
    return _result(s.command(device_id, "uninstall_app", {"appKey": cands[0]["appKey"]}, wait=120)) | {"uninstalled": cands[0]["name"]}


def update_request(s: Server, request_id: int, status: str, reply: str | None = None) -> Any:
    r = s.put(f"/api/requests/{int(request_id)}", {"status": status.upper(), "reply": reply})
    return {"id": r["id"], "status": r["status"], "reply": r.get("reply")}


# ---------------------------------------------------------------- registry

def _p(type_: str, desc: str, **extra) -> dict:
    return {"type": type_, "description": desc, **extra}


DEVICE_ID = _p("INTEGER", "Device ID (use list_devices or find_device_by_seat to find it)")

# name -> (function, description, parameters, required, risky)
TOOLS: dict[str, tuple[Callable, str, dict, list[str], bool]] = {
    "list_devices": (list_devices, "List lab computers with online state, CPU %, RAM %, foreground app and alerts.",
                     {"lab": _p("STRING", "Optional lab name filter"), "only_online": _p("BOOLEAN", "Only online devices")}, [], False),
    "find_device_by_seat": (find_device_by_seat, "Find the computer at a physical seat (row number and seat number).",
                            {"row": _p("INTEGER", "Row number"), "seat": _p("INTEGER", "Seat number in the row"),
                             "lab": _p("STRING", "Optional lab name")}, ["row", "seat"], False),
    "get_device": (get_device, "Get live details of one device.", {"device_id": DEVICE_ID}, ["device_id"], False),
    "get_summary": (get_summary, "Overall lab statistics: devices, online, alerts, apps in use, requests by status.", {}, [], False),
    "lock_device": (lock_device, "Lock the Windows session of a device (user must log in again).", {"device_id": DEVICE_ID}, ["device_id"], False),
    "send_message": (send_message, "Show a pop-up message on a device's screen.",
                     {"device_id": DEVICE_ID, "text": _p("STRING", "Message text")}, ["device_id", "text"], False),
    "list_installed_apps": (list_installed_apps, "List software installed on a device (Windows registry).",
                            {"device_id": DEVICE_ID, "name_filter": _p("STRING", "Optional name filter")}, ["device_id"], False),
    "list_processes": (list_processes, "List the top running processes of a device by memory.", {"device_id": DEVICE_ID}, ["device_id"], False),
    "get_catalog": (get_catalog, "List the admin-approved software that can be installed remotely.", {}, [], False),
    "list_requests": (list_requests, "List student software requests.",
                      {"status": _p("STRING", "PENDING, APPROVED, REJECTED or COMPLETED")}, [], False),
    "close_app": (close_app, "Force-close a running program on a device by process name (e.g. CandyCrush.exe).",
                  {"device_id": DEVICE_ID, "process_name": _p("STRING", "Executable name")}, ["device_id", "process_name"], True),
    "restart_device": (restart_device, "Restart a device (30 s warning).", {"device_id": DEVICE_ID}, ["device_id"], True),
    "shutdown_device": (shutdown_device, "Shut down a device (30 s warning).", {"device_id": DEVICE_ID}, ["device_id"], True),
    "install_software": (install_software, "Install software from the approved catalog on a device.",
                         {"device_id": DEVICE_ID, "software_name": _p("STRING", "Catalog software name")}, ["device_id", "software_name"], True),
    "uninstall_software": (uninstall_software, "Uninstall an installed application from a device.",
                           {"device_id": DEVICE_ID, "app_name": _p("STRING", "Installed application name")}, ["device_id", "app_name"], True),
    "update_request": (update_request, "Approve, reject or complete a student software request, with an optional reply.",
                       {"request_id": _p("INTEGER", "Request ID"), "status": _p("STRING", "APPROVED, REJECTED or COMPLETED"),
                        "reply": _p("STRING", "Reply to the student")}, ["request_id", "status"], True),
}


def describe(name: str, args: dict) -> str:
    pretty = ", ".join(f"{k}={v}" for k, v in args.items())
    return f"{name.replace('_', ' ')} ({pretty})"


def run(server: Server, name: str, args: dict) -> Any:
    fn = TOOLS[name][0]
    try:
        return fn(server, **args)
    except ServerError as e:
        return {"error": str(e)}
    except TypeError as e:
        return {"error": f"Bad arguments: {e}"}
