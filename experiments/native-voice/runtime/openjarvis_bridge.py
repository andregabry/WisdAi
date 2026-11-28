"""Non-blocking lateral OpenJarvis consultation engine operating over real local repos or WisdAI host UDS."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
from typing import Any, Awaitable, Callable, Dict, List, Optional

import httpx

from .contracts import (
    Cancellation,
    ExecutionError,
    FinalResult,
    PartialResult,
    ToolProgress,
    ToolRequest,
)


@dataclass
class _ActiveLateralRun:
    request: ToolRequest
    started_at: float
    phase: str = "queued"
    files_inspected: List[str] = field(default_factory=list)
    symbols_found: List[str] = field(default_factory=list)
    commands_executed: List[str] = field(default_factory=list)
    refinements: List[str] = field(default_factory=list)
    task: Optional[asyncio.Task[None]] = None
    cancelled: bool = False


class OpenJarvisLateralBridge:
    """Executes real lateral repository/agent queries asynchronously without blocking voice loop."""

    def __init__(
        self,
        *,
        workspace_root: Path,
        host_uds_path: Optional[str] = None,
        host_token: Optional[str] = None,
        on_event: Optional[Callable[[Any], Awaitable[None]]] = None,
    ) -> None:
        self.workspace_root = Path(workspace_root)
        self.host_uds_path = (host_uds_path or os.environ.get("WISDAI_HOST_UDS", "")).strip()
        self.host_token = (host_token if host_token is not None else os.environ.get("WISDAI_HOST_TOKEN", "")).strip()
        self.on_event = on_event
        self.active_run: Optional[_ActiveLateralRun] = None
        self.last_final_result: Optional[FinalResult] = None
        self.last_error: Optional[ExecutionError] = None
        self.cached_agents: Dict[str, Any] = self._probe_local_agents()
        self.event_log: List[Any] = []

    async def _emit(self, event: Any) -> None:
        self.event_log.append(event)
        if self.on_event is not None:
            await self.on_event(event)

    def has_active_task(self) -> bool:
        return self.active_run is not None and self.active_run.task is not None and not self.active_run.task.done()

    def current_status_snapshot(self) -> Dict[str, Any]:
        run = self.active_run
        if run is None:
            return {
                "running": False,
                "phase": "idle",
                "files_count": 0,
                "files_sample": [],
                "symbols_sample": [],
                "elapsed_ms": 0.0,
            }
        return {
            "running": self.has_active_task(),
            "request_id": run.request.request_id,
            "tool_name": run.request.tool_name,
            "project_name": run.request.project_name or self.workspace_root.name,
            "phase": run.phase,
            "files_count": len(run.files_inspected),
            "files_sample": run.files_inspected[:5],
            "symbols_sample": run.symbols_found[:6],
            "refinements": list(run.refinements),
            "elapsed_ms": round((time.perf_counter() - run.started_at) * 1000.0, 1),
        }

    def refine_active_task(self, additional_focus: str) -> bool:
        if not self.has_active_task() or self.active_run is None:
            return False
        self.active_run.refinements.append(additional_focus.strip())
        return True

    async def cancel_active_task(self, reason: str = "Solicitado pelo utilizador") -> Optional[Cancellation]:
        run = self.active_run
        if run is None or not self.has_active_task():
            return None
        run.cancelled = True
        if run.task is not None:
            run.task.cancel()
            try:
                await run.task
            except asyncio.CancelledError:
                pass
        cancel = Cancellation(request_id=run.request.request_id, reason=reason, preserve_active_agent_work=False)
        await self._emit(cancel)
        return cancel

    async def submit(self, request: ToolRequest) -> Optional[FinalResult]:
        self.last_final_result = None
        self.last_error = None
        if request.non_blocking:
            run = _ActiveLateralRun(request=request, started_at=time.perf_counter())
            self.active_run = run
            run.task = asyncio.create_task(self._execute_request(run))
            return None
        run = _ActiveLateralRun(request=request, started_at=time.perf_counter())
        self.active_run = run
        await self._execute_request(run)
        return self.last_final_result

    async def wait_active(self, timeout: Optional[float] = None) -> Optional[FinalResult]:
        if self.active_run and self.active_run.task:
            await asyncio.wait_for(self.active_run.task, timeout=timeout)
        return self.last_final_result

    def _call_wisdai_host_uds(self, tool: str, params: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        if not self.host_uds_path or not os.path.exists(self.host_uds_path):
            return None
        transport = httpx.HTTPTransport(uds=self.host_uds_path)
        headers = {"Content-Type": "application/json"}
        if self.host_token:
            headers["Authorization"] = f"Bearer {self.host_token}"
        with httpx.Client(transport=transport, base_url="http://wisdai-host.local", headers=headers, timeout=15.0) as client:
            resp = client.post("/v1/host/tool", json={"tool": tool, "params": params})
            if resp.is_success:
                return resp.json()
            return {"ok": False, "error": f"HTTP {resp.status_code}: {resp.text[:240]}"}

    async def _execute_request(self, run: _ActiveLateralRun) -> None:
        req = run.request
        target_dir = Path(req.project_path or self.workspace_root)
        try:
            if not target_dir.exists() or not target_dir.is_dir():
                err = ExecutionError(
                    request_id=req.request_id,
                    code="directory_not_found",
                    message=f"O diretório '{target_dir}' não existe neste Mac.",
                )
                self.last_error = err
                await self._emit(err)
                return

            # Prefer live WisdAI host UDS if active and requested
            if self.host_uds_path and os.path.exists(self.host_uds_path):
                run.phase = "forwarding_to_wisdai_host"
                await self._emit(
                    ToolProgress(
                        request_id=req.request_id,
                        phase=run.phase,
                        summary=f"Consultando host WisdAI para {req.tool_name}.",
                    )
                )
                host_res = await asyncio.to_thread(self._call_wisdai_host_uds, req.tool_name, req.params)
                if host_res is not None:
                    final = FinalResult(
                        request_id=req.request_id,
                        tool_name=req.tool_name,
                        ok=bool(host_res.get("ok", True)),
                        summary=json.dumps(host_res, ensure_ascii=False)[:600],
                        raw_payload=host_res,
                        elapsed_ms=round((time.perf_counter() - run.started_at) * 1000.0, 1),
                    )
                    self.last_final_result = final
                    await self._emit(final)
                    return

            # Standalone real inspection over local project files & tool probes
            run.phase = "scanning_workspace"
            await self._emit(
                ToolProgress(
                    request_id=req.request_id,
                    phase=run.phase,
                    summary=f"Validando repositório real em {target_dir.name}.",
                    elapsed_ms=round((time.perf_counter() - run.started_at) * 1000.0, 1),
                )
            )
            await asyncio.sleep(0.02)

            if req.tool_name in ("list_available_agents", "probe_environment"):
                agents = self._probe_local_agents()
                final = FinalResult(
                    request_id=req.request_id,
                    tool_name=req.tool_name,
                    ok=True,
                    summary=self._format_agents_summary(agents),
                    commands_executed=["which codex", "check ~/.local/bin/agy", "which claude"],
                    raw_payload=agents,
                    elapsed_ms=round((time.perf_counter() - run.started_at) * 1000.0, 1),
                )
                self.last_final_result = final
                await self._emit(final)
                return

            # Git inspection
            git_branch = await asyncio.to_thread(self._read_git_branch, target_dir)
            run.commands_executed.append("git rev-parse --abbrev-ref HEAD")

            # Discover and inspect real source files incrementally (pacing yields so foreground interruptions stay instant)
            candidates = await asyncio.to_thread(self._find_source_files, target_dir, req.params.get("focus"))
            step_delay = float(req.params.get("step_delay_sec", 0.04))
            symbol_rx = re.compile(r"\b(?:class|struct|actor|enum|protocol|def|func)\s+([A-Za-z_][A-Za-z0-9_]*)")

            for idx, rel_file in enumerate(candidates[:12]):
                if run.cancelled:
                    raise asyncio.CancelledError()
                full_file = target_dir / rel_file
                text = await asyncio.to_thread(self._safe_read_head, full_file)
                found_here = symbol_rx.findall(text)[:5]
                run.files_inspected.append(rel_file)
                for sym in found_here:
                    if sym not in run.symbols_found:
                        run.symbols_found.append(sym)
                if idx in (1, 5):
                    run.phase = f"inspecting_files ({idx + 1}/{min(len(candidates), 12)})"
                    await self._emit(
                        ToolProgress(
                            request_id=req.request_id,
                            phase=run.phase,
                            summary=f"Analisando {Path(rel_file).name}",
                            files_inspected=list(run.files_inspected),
                            symbols_found=list(run.symbols_found),
                            elapsed_ms=round((time.perf_counter() - run.started_at) * 1000.0, 1),
                        )
                    )
                if idx == 3:
                    await self._emit(
                        PartialResult(
                            request_id=req.request_id,
                            summary=(
                                f"Já li {len(run.files_inspected)} ficheiros em {target_dir.name} "
                                f"(branch {git_branch}), identificando {', '.join(run.symbols_found[:3])}."
                            ),
                            facts=[
                                f"Branch atual: {git_branch}",
                                f"Ficheiros lidos até agora: {', '.join(Path(f).name for f in run.files_inspected)}",
                            ],
                            files_inspected=list(run.files_inspected),
                            symbols_found=list(run.symbols_found),
                        )
                    )
                # Check any live refinement pushed mid-run
                if run.refinements:
                    focus_hint = run.refinements[-1]
                    extra = await asyncio.to_thread(self._find_source_files, target_dir, focus_hint)
                    for ef in extra[:3]:
                        if ef not in candidates:
                            candidates.append(ef)
                await asyncio.sleep(step_delay)

            agents = self._probe_local_agents()
            elapsed = round((time.perf_counter() - run.started_at) * 1000.0, 1)
            run.phase = "completed"
            summary = (
                f"Inspecionei {len(run.files_inspected)} ficheiros reais do projeto {target_dir.name} "
                f"na branch {git_branch}. Principais componentes encontrados: "
                f"{', '.join(run.symbols_found[:6]) or 'módulos estruturais verificados'}."
            )
            if run.refinements:
                summary += f" Também incorporei seu ajuste adicional sobre {run.refinements[-1]}."
            final = FinalResult(
                request_id=req.request_id,
                tool_name=req.tool_name,
                ok=True,
                summary=summary,
                files_inspected=list(run.files_inspected),
                symbols_found=list(run.symbols_found),
                commands_executed=list(run.commands_executed),
                raw_payload={
                    "project": target_dir.name,
                    "git_branch": git_branch,
                    "agents": agents,
                    "refinements": list(run.refinements),
                },
                elapsed_ms=elapsed,
            )
            self.last_final_result = final
            await self._emit(final)
        except asyncio.CancelledError:
            run.phase = "cancelled"
            raise
        except Exception as exc:
            err = ExecutionError(
                request_id=req.request_id,
                code="execution_failed",
                message=str(exc),
            )
            self.last_error = err
            await self._emit(err)

    @staticmethod
    def _safe_read_head(path: Path, max_bytes: int = 8192) -> str:
        try:
            with path.open("r", encoding="utf-8", errors="ignore") as f:
                return f.read(max_bytes)
        except OSError:
            return ""

    @staticmethod
    def _read_git_branch(repo_dir: Path) -> str:
        try:
            res = subprocess.run(
                ["git", "-C", str(repo_dir), "rev-parse", "--abbrev-ref", "HEAD"],
                capture_output=True,
                text=True,
                timeout=3.0,
                check=False,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout.strip()
        except Exception:
            pass
        return "desconhecida"

    @staticmethod
    def _find_source_files(repo_dir: Path, focus: Optional[str] = None) -> List[str]:
        exts = {".swift", ".py", ".md", ".ts", ".js", ".rs"}
        priority_terms = [t.lower() for t in (focus or "").split() if len(t) >= 3]
        matched: List[str] = []
        others: List[str] = []
        for root, dirs, files in os.walk(repo_dir):
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("node_modules", "venv", ".build", "build")]
            for name in sorted(files):
                p = Path(root) / name
                if p.suffix.lower() not in exts:
                    continue
                rel = str(p.relative_to(repo_dir))
                if priority_terms and any(term in rel.lower() for term in priority_terms):
                    matched.append(rel)
                else:
                    others.append(rel)
                if len(matched) + len(others) >= 80:
                    break
            if len(matched) + len(others) >= 80:
                break
        # Prioritize voice/orchestrator or requested focus files first cleanly
        voice_first = sorted(others, key=lambda x: (0 if "voice" in x.lower() or "orchestrator" in x.lower() else 1, x))
        return matched + voice_first

    @staticmethod
    def _probe_local_agents() -> Dict[str, Any]:
        agy_local = Path.home() / ".local/bin/agy"
        codex_app = Path("/Applications/WisdAI.app/Contents/MacOS/codex")
        installed = []
        unavailable = []
        if agy_local.is_file() or shutil.which("agy"):
            installed.append("Gemini Antigravity")
        else:
            unavailable.append("Gemini Antigravity")
        if codex_app.is_file() or shutil.which("codex"):
            installed.append("Codex")
        else:
            unavailable.append("Codex")
        if shutil.which("claude"):
            installed.append("Claude Code")
        else:
            unavailable.append("Claude Code (CLI ausente)")
        return {"installed": installed, "unavailable": unavailable}

    @staticmethod
    def _format_agents_summary(agents: Dict[str, Any]) -> str:
        inst = ", ".join(agents.get("installed") or []) or "nenhum"
        unav = ", ".join(agents.get("unavailable") or []) or "nenhum"
        return f"Agentes disponíveis no ambiente: {inst}. Indisponíveis no momento: {unav}."
