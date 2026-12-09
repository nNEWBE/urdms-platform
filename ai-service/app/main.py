"""URDMS JARVIS AI service.

FastAPI + Gemini function calling. The Flutter console sends the user's JWT; every tool
runs against the Core Server with that token, so permissions and auditing stay server-side.
Risky tools are never executed directly: they become "pending" actions that a human must
confirm in the UI (POST /confirm).
"""
from __future__ import annotations

import base64
import os
import re
import time
import uuid
from typing import Any

from fastapi import FastAPI, Header, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field

from . import tools
from .tools import Server, ServerError

MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash")
API_KEY = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
MAX_STEPS = 8
PENDING_TTL = 300

SYSTEM = """You are JARVIS, the voice assistant of URDMS, a university computer-lab management system.
You help lab assistants and teachers monitor and manage lab PCs using the provided tools.
Rules:
- Always use tools to get facts; never invent devices, IDs or results.
- Devices are identified by numeric ID. Teachers often say "row 3 seat 2" or "PC 3-2": use find_device_by_seat.
- "Playing games" / "distracted" means a device has an alert or a game in foregroundApp.
- Some actions (close app, restart, shutdown, install, uninstall, request decisions) return PENDING_CONFIRMATION:
  tell the user clearly what will happen and that they must press Confirm. Never claim it was done.
- Keep answers short and spoken-friendly (1-4 sentences), no markdown tables.
"""

app = FastAPI(title="URDMS JARVIS", version="1.0.0")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])

_pending: dict[str, dict[str, Any]] = {}
_client = None


def gemini():
    global _client
    if not API_KEY:
        return None
    if _client is None:
        from google import genai
        _client = genai.Client(api_key=API_KEY)
    return _client


class Turn(BaseModel):
    role: str
    text: str


class ChatReq(BaseModel):
    message: str = Field(min_length=1, max_length=2000)
    history: list[Turn] = []


class VoiceReq(BaseModel):
    audio: str  # base64
    mimeType: str = "audio/wav"
    history: list[Turn] = []


class PendingReq(BaseModel):
    id: str


def auth(authorization: str | None) -> tuple[Server, dict]:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "Missing login token")
    s = Server(authorization[7:])
    try:
        me = s.get("/api/me")
    except ServerError as e:
        raise HTTPException(401, f"Login rejected by URDMS server: {e}")
    except Exception as e:
        raise HTTPException(502, f"Cannot reach URDMS server at {tools.SERVER}: {e}")
    return s, me


def _declarations():
    from google.genai import types
    decls = []
    for name, (_, desc, params, required, risky) in tools.TOOLS.items():
        d = desc + (" Requires human confirmation." if risky else "")
        schema = {"type": "OBJECT", "properties": params, "required": required} if params else None
        decls.append(types.FunctionDeclaration(name=name, description=d, parameters=schema))
    return [types.Tool(function_declarations=decls)]


def _call_tool(server: Server, me: dict, name: str, args: dict, actions: list, pending: list) -> Any:
    if name not in tools.TOOLS:
        return {"error": f"Unknown tool {name}"}
    if tools.TOOLS[name][4]:  # risky -> approval gate
        pid = uuid.uuid4().hex
        desc = tools.describe(name, args)
        _pending[pid] = {"tool": name, "args": args, "user": me.get("username"), "at": time.time(), "description": desc}
        pending.append({"id": pid, "description": desc})
        return {"status": "PENDING_CONFIRMATION", "description": desc}
    result = tools.run(server, name, args)
    status = result.get("status") if isinstance(result, dict) else "OK"
    actions.append({"tool": name, "args": args, "status": status or ("error" if isinstance(result, dict) and "error" in result else "OK")})
    return result


def _agent(server: Server, me: dict, message: str, history: list[Turn]) -> dict:
    client = gemini()
    if client is None:
        return offline(server, me, message)
    from google.genai import types

    contents = [types.Content(role="model" if t.role == "model" else "user", parts=[types.Part(text=t.text)]) for t in history[-16:]]
    contents.append(types.Content(role="user", parts=[types.Part(text=message)]))
    config = types.GenerateContentConfig(
        system_instruction=SYSTEM + f"\nThe current user is {me.get('username')} with role {me.get('role')}.",
        tools=_declarations(),
        automatic_function_calling=types.AutomaticFunctionCallingConfig(disable=True),
        temperature=0.2,
    )
    actions: list = []
    pending: list = []
    try:
        for _ in range(MAX_STEPS):
            resp = client.models.generate_content(model=MODEL, contents=contents, config=config)
            calls = resp.function_calls or []
            if not calls:
                return {"reply": (resp.text or "Done.").strip(), "actions": actions, "pending": pending}
            contents.append(resp.candidates[0].content)
            parts = []
            for c in calls:
                result = _call_tool(server, me, c.name, dict(c.args or {}), actions, pending)
                parts.append(types.Part.from_function_response(name=c.name, response={"result": result}))
            contents.append(types.Content(role="user", parts=parts))
        return {"reply": "I stopped after several steps; please narrow the request.", "actions": actions, "pending": pending}
    except Exception as e:  # network down, quota, invalid key ...
        fb = offline(server, me, message)
        code = getattr(e, "code", None)
        why = {404: "the AI model name is not available for this key", 429: "the Gemini quota is used up, try again in a minute",
               401: "the Gemini key was rejected", 403: "the Gemini key was rejected"}.get(code, f"error {code or type(e).__name__}")
        fb["reply"] = f"(Smart answers are paused: {why}. Using basic offline commands.) " + fb["reply"]
        return fb


# ---------------------------------------------------------------- offline fallback (LAN without internet)

def offline(server: Server, me: dict, text: str) -> dict:
    """Small rule-based command parser so basic voice/text commands work without Gemini."""
    t = text.lower()
    actions: list = []
    pending: list = []

    def resolve() -> dict | None:
        m = re.search(r"row\s*(\d+)\D+(?:seat|pc|computer)?\s*(\d+)", t) or re.search(r"\b(\d+)\s*-\s*(\d+)\b", t)
        if m:
            d = tools.find_device_by_seat(server, int(m.group(1)), int(m.group(2)))
            return d if "id" in d else None
        m = re.search(r"(?:device|pc|computer|id)\s*#?\s*(\d+)", t)
        if m:
            try:
                return tools.get_device(server, int(m.group(1)))
            except ServerError:
                return None
        return None

    try:
        if any(w in t for w in ("game", "playing", "alert", "distract", "candy")):
            bad = [d for d in tools.list_devices(server) if d.get("alert")]
            reply = "No alerts right now." if not bad else "; ".join(f"{d['name']}: {d['alert']}" for d in bad)
        elif "lock" in t:
            d = resolve()
            if not d:
                reply = "Which PC? Say for example: lock row 3 seat 2."
            else:
                r = _call_tool(server, me, "lock_device", {"device_id": d["id"]}, actions, pending)
                reply = f"Lock {d['name']}: {r.get('status')}."
        elif any(w in t for w in ("restart", "shutdown", "shut down")):
            d = resolve()
            name = "restart_device" if "restart" in t else "shutdown_device"
            if not d:
                reply = "Which PC? Say for example: restart row 3 seat 2."
            else:
                _call_tool(server, me, name, {"device_id": d["id"]}, actions, pending)
                reply = f"{name.split('_')[0].capitalize()} {d['name']} needs your confirmation."
        elif "cpu" in t or "overload" in t or "usage" in t:
            on = [d for d in tools.list_devices(server, only_online=True)]
            on.sort(key=lambda d: d.get("cpuPercent") or 0, reverse=True)
            reply = "No devices online." if not on else "Highest CPU: " + ", ".join(f"{d['name']} {d.get('cpuPercent')}%" for d in on[:5])
        elif "request" in t:
            rs = tools.list_requests(server, "PENDING")
            reply = f"{len(rs)} pending request(s). " + "; ".join(f"#{r['id']} {r['software']} from {r['deviceName']}" for r in rs[:5])
        else:
            ds = tools.list_devices(server)
            on = sum(1 for d in ds if d["online"])
            reply = (f"{on} of {len(ds)} devices are online. Offline mode understands: games/alerts, lock row X seat Y, "
                     "restart/shutdown row X seat Y, CPU usage, requests.")
    except ServerError as e:
        reply = f"Server error: {e}"
    return {"reply": reply, "actions": actions, "pending": pending}


# ---------------------------------------------------------------- endpoints

@app.get("/health")
def health():
    return {"status": "ok", "gemini": bool(API_KEY), "model": MODEL, "server": tools.SERVER}


@app.post("/chat")
def chat(req: ChatReq, authorization: str | None = Header(default=None)):
    server, me = auth(authorization)
    return _agent(server, me, req.message.strip(), req.history)


@app.post("/voice")
def voice(req: VoiceReq, authorization: str | None = Header(default=None)):
    server, me = auth(authorization)
    client = gemini()
    if client is None:
        raise HTTPException(503, "Voice needs GEMINI_API_KEY (and internet). Type the command instead - offline mode understands basic commands.")
    from google.genai import types
    try:
        audio = base64.b64decode(req.audio, validate=True)
    except Exception:
        raise HTTPException(400, "audio must be base64")
    if len(audio) > 10 * 1024 * 1024:
        raise HTTPException(413, "Recording too long")
    try:
        tr = client.models.generate_content(
            model=MODEL,
            contents=[types.Part.from_bytes(data=audio, mime_type=req.mimeType),
                      "Transcribe this spoken command exactly (English or Bangla). Output only the transcript."],
        )
        transcript = (tr.text or "").strip()
    except Exception as e:
        raise HTTPException(502, f"Gemini transcription failed: {e}")
    if not transcript:
        return {"transcript": "", "reply": "I didn't catch that. Please try again.", "actions": [], "pending": []}
    out = _agent(server, me, transcript, req.history)
    out["transcript"] = transcript
    return out


# ---------------------------------------------------------------- Gemini Live (speech-to-speech)
# The app opens a WebSocket straight to Google with a one-use token minted here, so the real API key never
# leaves this service. Tool calls the model makes come back to POST /live/tool, which runs them with the
# user's own JWT (same permissions, audit and confirmation gate as typed chat).

LIVE_MODEL = os.environ.get("GEMINI_LIVE_MODEL", "gemini-3.1-flash-live-preview")
LIVE_VOICE = os.environ.get("JARVIS_VOICE", "Charon")

LIVE_SYSTEM = SYSTEM + """
You are speaking aloud in a live voice conversation with a lab teacher or assistant.
- Answer in one to three short spoken sentences. Never read out IDs, JSON or long lists; summarise ("three PCs are online, row 2 seat 4 has an alert").
- Understand English and Bangla and reply in the language the user spoke.
- Before a tool that needs confirmation, say what will happen and that they must press Confirm on screen; never claim it was done.
- Say one short line like "Let me check" while a tool runs.
"""


LIVE_VOICES = {"Aoede", "Kore", "Zephyr", "Leda", "Charon", "Puck", "Fenrir", "Orus"}


class LiveReq(BaseModel):
    voice: str = ""
    language: str = "en"
    localTime: str = ""


class LiveToolReq(BaseModel):
    name: str
    args: dict[str, Any] = {}


@app.post("/live/session")
def live_session(req: LiveReq, authorization: str | None = Header(default=None)):
    _, me = auth(authorization)
    if not API_KEY:
        raise HTTPException(503, "Voice needs GEMINI_API_KEY on the JARVIS service (and internet).")
    import httpx
    model = f"models/{LIVE_MODEL}"
    is31 = "3.1" in LIVE_MODEL
    decls = []
    for name, (_, desc, params, required, risky) in tools.TOOLS.items():
        d = {"name": name, "description": desc + (" Requires human confirmation." if risky else "")}
        if params:
            d["parameters"] = {"type": "OBJECT", "properties": params, "required": required}
        decls.append(d)
    when = req.localTime[:80] or time.strftime("%Y-%m-%d %H:%M")
    setup = {
        "model": model,
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": req.voice if req.voice in LIVE_VOICES else LIVE_VOICE}}},
            **({"thinkingConfig": {"thinkingLevel": "minimal"}} if is31 else {"thinkingConfig": {"thinkingBudget": 0}}),
        },
        "systemInstruction": {"parts": [{"text": LIVE_SYSTEM + f" Current time: {when}. The user is {me.get('username')} (role {me.get('role')})."}]},
        "tools": [{"functionDeclarations": decls}],
        "inputAudioTranscription": {"languageCodes": ["en-US", "bn-BD"]},
        "outputAudioTranscription": {},
        "realtimeInputConfig": {
            "automaticActivityDetection": {"startOfSpeechSensitivity": "START_SENSITIVITY_LOW", "endOfSpeechSensitivity": "END_SENSITIVITY_HIGH", "prefixPaddingMs": 200, "silenceDurationMs": 320},
            "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
        },
        "contextWindowCompression": {"slidingWindow": {}, "triggerTokens": "16000"},
    }
    from datetime import datetime, timedelta, timezone
    now = datetime.now(timezone.utc)
    try:
        r = httpx.post(
            "https://generativelanguage.googleapis.com/v1alpha/auth_tokens",
            headers={"x-goog-api-key": API_KEY},
            json={"uses": 1, "expireTime": (now + timedelta(minutes=12)).isoformat(), "newSessionExpireTime": (now + timedelta(minutes=1)).isoformat(), "bidiGenerateContentSetup": setup},
            timeout=15,
        )
    except Exception as e:
        raise HTTPException(502, f"Cannot reach Gemini: {type(e).__name__}")
    data = r.json() if r.content else {}
    if r.status_code != 200 or not data.get("name"):
        msg = (data.get("error") or {}).get("message", "") if isinstance(data, dict) else ""
        raise HTTPException(502, f"Gemini refused the voice session ({r.status_code}): {msg[:200]}".replace(API_KEY, "***"))
    return {
        "url": "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1alpha.GenerativeService.BidiGenerateContentConstrained?access_token=" + data["name"],
        "setup": setup,
    }


@app.post("/live/tool")
def live_tool(req: LiveToolReq, authorization: str | None = Header(default=None)):
    server, me = auth(authorization)
    actions: list = []
    pending: list = []
    result = _call_tool(server, me, req.name, req.args, actions, pending)
    return {"result": result, "actions": actions, "pending": pending}


def _take_pending(pid: str, me: dict) -> dict:
    now = time.time()
    for k in [k for k, v in _pending.items() if now - v["at"] > PENDING_TTL]:
        _pending.pop(k, None)
    p = _pending.get(pid)
    if not p:
        raise HTTPException(404, "This confirmation expired or was already handled")
    if p["user"] != me.get("username"):
        raise HTTPException(403, "Only the user who asked can confirm this action")
    return _pending.pop(pid)


@app.post("/confirm")
def confirm(req: PendingReq, authorization: str | None = Header(default=None)):
    server, me = auth(authorization)
    p = _take_pending(req.id, me)
    result = tools.run(server, p["tool"], p["args"])
    if isinstance(result, dict) and result.get("error"):
        reply = f"Could not {p['description']}: {result['error']}"
    elif isinstance(result, dict):
        reply = f"Done: {p['description']} -> {result.get('status', 'OK')}. {str(result.get('output') or '')[:300]}".strip()
    else:
        reply = f"Done: {p['description']}."
    status = result.get("status", "error" if "error" in result else "OK") if isinstance(result, dict) else "OK"
    return {"reply": reply, "actions": [{"tool": p["tool"], "args": p["args"], "status": status}], "pending": []}


@app.post("/cancel")
def cancel(req: PendingReq, authorization: str | None = Header(default=None)):
    _, me = auth(authorization)
    _take_pending(req.id, me)
    return {"status": "cancelled"}
