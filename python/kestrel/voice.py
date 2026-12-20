"""Voice input for the Python version: record from the mic until Enter, transcribe with Gemini.

Needs: pip install sounddevice numpy  (and Microphone permission for your terminal app).
Optional: speaking replies uses macOS's built-in `say` command.
"""

from __future__ import annotations

import io
import subprocess
import wave

RATE = 16_000


def record_until_enter(max_seconds: int = 60) -> bytes:
    """Records mono 16 kHz audio until the user presses Enter; returns WAV bytes."""
    import numpy as np  # type: ignore
    import sounddevice as sd  # type: ignore

    chunks = []

    def callback(indata, frames, time_info, status):  # noqa: ARG001
        chunks.append(indata.copy())

    with sd.InputStream(samplerate=RATE, channels=1, dtype="int16", callback=callback):
        input("  🎙  Listening… press Enter to stop. ")
    if not chunks:
        return b""
    audio = np.concatenate(chunks)[: RATE * max_seconds]
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(audio.tobytes())
    return buf.getvalue()


def speak(text: str) -> None:
    """Reads a reply aloud with macOS `say` (no network)."""
    try:
        subprocess.Popen(["say", text[:1000]])
    except OSError:
        pass
