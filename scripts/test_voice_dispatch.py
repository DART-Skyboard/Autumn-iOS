#!/usr/bin/env python3
"""Voice-final dispatch + plus-overlay regression checks (source-level,
runs anywhere; CI compiles the Swift)."""
import pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
vm = (root / "Sources/AutumnApp/ChatViewModel.swift").read_text()
chat = (root / "Sources/AutumnApp/ChatView.swift").read_text()
checks = [
    # Endpoint: stable transcript dispatches even if VAD stuck active,
    # and the timer reschedules instead of dropping the final.
    ("voiceEndpointReady(stableFor" in vm, "endpoint decision exists"),
    ("stableFor >= 1.2" in vm, "stable transcript overrides stuck VAD"),
    ("self.scheduleEndpoint(delay: 0.4)" in vm, "timer reschedules, never drops"),
    ("guard let self, self.isListening, !self.voiceActive" not in vm,
     "old drop-the-final guard gone"),
    # Final feeds same allocation queue as typed, bypassing composer.
    ('enqueuePrompt(text: text, attachments: [], source: "voice")' in vm,
     "voice final enqueues into unified allocation queue"),
    ("flushPendingVoice()" in vm, "hang-up/stop/error flush recognized final"),
    ("autoSendVoice(text, restart: false)" in vm, "flush does not restart mic"),
    # Plus menu: overlay layer anchored to +, not in layout flow.
    (".overlay(alignment: .bottom)" in chat, "plus stack is overlay"),
    ("ZStack(alignment: .bottom)" not in chat, "stack out of layout stack"),
    (".frame(height: 54)" in chat, "prompt area fixed height"),
]
failed = [name for ok, name in checks if not ok]
for ok, name in checks:
    print(("PASS " if ok else "FAIL ") + name)
sys.exit(1 if failed else 0)
