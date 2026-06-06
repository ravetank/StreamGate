# 🎛️ StreamGate

> **Deterministic Live Stream System State Controller for Windows**

---

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-blue?logo=powershell)
![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11-lightgrey)
![State](https://img.shields.io/badge/Mode-ARM%20%7C%20RESTORE%20%7C%20TOGGLE%20%7C%20STATUS-purple)
![Type](https://img.shields.io/badge/System-Control%20Orchestration-critical)

---

## 📌 Overview

StreamGate is a **system-state orchestration tool** designed for live streaming environments where background processes, Windows services, and security subsystems can introduce latency, jitter, or instability.

It enforces a deterministic workflow:

> **ARM → STREAM → RESTORE**

---

## 🧠 Core Concept

Windows is not deterministic under load transitions.

StreamGate solves this by enforcing a controlled state change:

* Snapshot system state
* Reduce background interference
* Enter streaming-ready mode
* Restore original state after session

---

## ⚙️ Features

### 🧩 System State Management

* Captures active system configuration before changes
* Restores only modified services
* Prevents state drift between sessions

### 🛑 Service Control Layer

* Stops selected background services safely
* Handles per-session dynamic Windows services
* Avoids hardcoded dependency failures

### 🧬 Defender State Management

* Captures Microsoft Defender configuration
* Temporarily disables real-time protections
* Restores exact pre-stream state

### 💾 Snapshot System

* JSON-based persistence
* Timestamped ARM state capture
* Safe restore fallback behavior

### 🔁 Lifecycle Modes

* ARM (prepare system)
* RESTORE (revert system)
* TOGGLE (interactive session mode)
* STATUS (inspection mode)

---

## 🚀 Quick Start

### ARM system for streaming

```powershell
.\StreamGate.ps1 -Mode ARM
```

ARM refuses to run if a snapshot already exists (to avoid corrupting the saved
baseline). Run `-Mode RESTORE` first, or pass `-Force` to overwrite:

```powershell
.\StreamGate.ps1 -Mode ARM -Force
```

---

### Restore system after stream

```powershell
.\StreamGate.ps1 -Mode RESTORE
```

---

### Interactive session mode

```powershell
.\StreamGate.ps1
```

---

### Check system state

```powershell
.\StreamGate.ps1 -Mode STATUS
```

---

## 📁 Project Structure

```text
StreamGate/
│
├── StreamGate.ps1
├── README.md
├── .gitignore
└── %ProgramData%\StreamGate\ (runtime)
    ├── StreamGate_Snapshot.json
    └── StreamGate.log
```

> The snapshot and log live under `%ProgramData%\StreamGate\` (a fixed,
> machine-wide location) so that separate ARM and RESTORE invocations resolve
> the same files regardless of the account/elevation context.

> In TOGGLE mode, once ARM succeeds the system is always restored on exit
> (even if the wait is interrupted), so it is never left in an armed state.

---

## 🧬 System Behavior

### ARM Phase

* Captures Defender state
* Shuts down WSL subsystem
* Stops targeted Windows services
* Writes snapshot to disk

### RESTORE Phase

* Loads snapshot
* Restores Defender configuration
* Restarts stopped services
* Deletes snapshot file

---

## ⚠️ Requirements

* Windows 10 / 11
* PowerShell 5.1+
* Administrator privileges
* Microsoft Defender PowerShell module enabled

---

## 🧪 Design Guarantees

* ✔ No permanent system modification
* ✔ Snapshot-driven restoration
* ✔ Per-session service resolution
* ✔ Fail-safe restore behavior

---

## 🛡️ Security Notes

StreamGate modifies system-level security settings:

* Microsoft Defender real-time protection is temporarily disabled during ARM
* Windows may override settings depending on policy (Tamper Protection / GPO)

StreamGate restores *intent state*, not enforced policy state.

---

## 🎯 Intended Use Cases

* Live streaming (OBS, Twitch, multi-source production)
* Low-latency audio workflows
* Real-time GPU-heavy workloads
* Controlled performance mode switching
* Broadcast-style system staging

---

## 🔁 Example Workflow

```powershell
# Prepare system
.\StreamGate.ps1 -Mode ARM

# Launch streaming stack
obs64.exe

# Restore system afterward
.\StreamGate.ps1 -Mode RESTORE
```

---

## 🧭 Philosophy

StreamGate is not a performance optimizer.

It is a **state transition controller** designed to make Windows behave predictably during real-time workload changes.

---

## 📜 License

Use, modify, and adapt freely for personal or production workflows.

---

## 🧠 Author

Built for deterministic streaming workflows and real-time system control environments.

---
