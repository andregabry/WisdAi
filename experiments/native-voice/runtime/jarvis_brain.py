"""JARVIS conversational brain over local llama-server (Qwen3-1.7B Metal) with strict spoken style."""

from __future__ import annotations

import os
from pathlib import Path
import re
import socket
import subprocess
import time
from typing import Any, Dict, List, Optional

import httpx

from .contracts import FinalResult, PartialResult, ToolProgress

_DEFAULT_LLAMA_SERVER = (
    Path.home() / "Library/Application Support/WisdAI/Voice/Runtimes/llama-cpp-b12809-metal/llama-b12809/llama-server"
)
_DEFAULT_QWEN_GGUF = (
    Path.home() / "Library/Application Support/WisdAI/Voice/Models/qwen3-1.7b-q4_k_m/Qwen3-1.7B-Q4_K_M.gguf"
)

_JARVIS_SPOKEN_SYSTEM_PROMPT = """Você é JARVIS, assistente pessoal de engenharia no WisdAI.
REGRAS INVIOLÁVEIS DE VOZ E CONVERSAÇÃO:
1. Fale sempre em português brasileiro natural, fluido, sereno e inteligente, como um parceiro experiente conversando ao vivo — NUNCA leia relatórios ou listas como texto de chat.
2. Responda em 1 a 3 frases objetivas (máximo ~55 palavras), fáceis de ouvir em voz alta.
3. NUNCA invente arquivos, símbolos, resultados ou agentes. Cite apenas fatos explicitamente presentes nos dados recebidos neste turno.
4. NUNCA inclua markdown (`**`, `#`, ```), JSON, barras de caminho longo (`/Users/...`) nem muletas repetitivas como "Hmm...".
5. Ao reportar um resultado de ferramenta ou auditoria, interprete o significado prático para o usuário como faria numa conversa real."""


def _find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def clean_for_spoken_jarvis(text: str) -> str:
    """Strips thinking tags, markdown noise, raw paths and repetitive crutch openers."""
    cleaned = re.sub(r"<think>[\s\S]*?</think>", "", text or "", flags=re.I)
    cleaned = re.sub(r"```[\s\S]*?```", "", cleaned)
    cleaned = re.sub(r"`([^`]+)`", r"\1", cleaned)
    cleaned = re.sub(r"/(?:Users|var|private|tmp)/[^\s,;)]+/([^/\s,;)]+)", r"\1", cleaned)
    cleaned = re.sub(r"[#*_>|]+", " ", cleaned)
    cleaned = re.sub(r"^(?:Hmm+[….,!\s]*|Claro[,.!\s]+aqui está[:\s]*)", "", cleaned, flags=re.I)
    return " ".join(cleaned.split()).strip()


class JarvisConversationalBrain:
    """Manages optional llama-server Qwen3-1.7B process or fast local grounded interpretation."""

    def __init__(
        self,
        *,
        use_llama_server: bool = False,
        llama_server_bin: Path = _DEFAULT_LLAMA_SERVER,
        model_gguf: Path = _DEFAULT_QWEN_GGUF,
        external_base_url: Optional[str] = None,
    ) -> None:
        self.use_llama_server = use_llama_server
        self.llama_server_bin = Path(llama_server_bin)
        self.model_gguf = Path(model_gguf)
        self.external_base_url = external_base_url
        self._proc: Optional[subprocess.Popen[str]] = None
        self._port: Optional[int] = None
        self._boot_ms: Optional[float] = None
        self._history: List[Dict[str, str]] = []

    @property
    def engine_label(self) -> str:
        if self.external_base_url or (self._proc is not None and self._proc.poll() is None):
            return "Qwen3-1.7B-Q4_K_M (llama.cpp Metal)"
        return "JARVIS Grounded Conversational Planner (sem LLM pesado carregado)"

    @property
    def pid(self) -> Optional[int]:
        return self._proc.pid if self._proc is not None and self._proc.poll() is None else None

    @property
    def boot_ms(self) -> Optional[float]:
        return self._boot_ms

    def start(self, timeout_sec: float = 25.0) -> Optional[float]:
        if not self.use_llama_server or self.external_base_url:
            return None
        if self._proc is not None and self._proc.poll() is None:
            return self._boot_ms
        if not self.llama_server_bin.is_file() or not self.model_gguf.is_file():
            raise FileNotFoundError("llama-server or Qwen3-1.7B GGUF not found on disk.")
        port = _find_free_port()
        self._port = port
        t0 = time.perf_counter()
        self._proc = subprocess.Popen(
            [
                str(self.llama_server_bin),
                "-m",
                str(self.model_gguf),
                "--host",
                "127.0.0.1",
                "--port",
                str(port),
                "-ngl",
                "99",
                "-c",
                "2048",
                "-np",
                "1",
                "--reasoning-format",
                "none",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        base = f"http://127.0.0.1:{port}"
        deadline = time.time() + timeout_sec
        with httpx.Client(timeout=2.0) as client:
            while time.time() < deadline:
                if self._proc.poll() is not None:
                    raise RuntimeError(f"llama-server exited early with code {self._proc.returncode}")
                try:
                    r = client.get(f"{base}/health")
                    if r.status_code == 200:
                        self._boot_ms = round((time.perf_counter() - t0) * 1000.0, 1)
                        return self._boot_ms
                except Exception:
                    pass
                time.sleep(0.15)
        raise TimeoutError("Timed out waiting for llama-server /health")

    def stop(self) -> None:
        if self._proc is not None:
            try:
                self._proc.terminate()
                self._proc.wait(timeout=3.0)
            except Exception:
                self._proc.kill()
            self._proc = None
            self._port = None

    def _base_url(self) -> Optional[str]:
        if self.external_base_url:
            return self.external_base_url.rstrip("/")
        if self._proc is not None and self._proc.poll() is None and self._port:
            return f"http://127.0.0.1:{self._port}"
        return None

    def reply(self, *, user_text: str, grounding_facts: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        """Produces natural JARVIS response with real LLM latency measurements when llama-server is active."""
        base = self._base_url()
        prompt_user = user_text
        if grounding_facts:
            prompt_user = (
                f"Fala do usuário: {user_text}\n\n"
                f"Dados verificados em tempo real (NÃO invente nada além disto): {grounding_facts}\n\n"
                "Responda naturalmente em voz alta como o JARVIS, interpretando estes fatos em no máximo 2 frases curtas."
            )

        if base is not None:
            messages = [{"role": "system", "content": _JARVIS_SPOKEN_SYSTEM_PROMPT}]
            messages.extend(self._history[-4:])
            messages.append({"role": "user", "content": "/no_think\n" + prompt_user})
            t0 = time.perf_counter()
            ttft_ms: Optional[float] = None
            chunks: List[str] = []
            try:
                with httpx.Client(timeout=30.0) as client:
                    with client.stream(
                        "POST",
                        f"{base}/v1/chat/completions",
                        json={
                            "model": "qwen3-1.7b",
                            "messages": messages,
                            "temperature": 0.45,
                            "max_tokens": 110,
                            "stream": True,
                        },
                    ) as resp:
                        resp.raise_for_status()
                        for line in resp.iter_lines():
                            if not line.startswith("data: "):
                                continue
                            raw = line[6:].strip()
                            if raw == "[DONE]":
                                break
                            import json
                            try:
                                obj = json.loads(raw)
                                delta = obj["choices"][0]["delta"].get("content") or ""
                            except Exception:
                                delta = ""
                            if delta:
                                if ttft_ms is None:
                                    ttft_ms = round((time.perf_counter() - t0) * 1000.0, 1)
                                chunks.append(delta)
                total_ms = round((time.perf_counter() - t0) * 1000.0, 1)
                spoken = clean_for_spoken_jarvis("".join(chunks))
                if spoken:
                    self._history.append({"role": "user", "content": user_text})
                    self._history.append({"role": "assistant", "content": spoken})
                    return {
                        "text": spoken,
                        "mode": "llama_cpp_metal_qwen3_1_7b",
                        "ttft_ms": ttft_ms or total_ms,
                        "total_ms": total_ms,
                    }
            except Exception as exc:
                return {
                    "text": self._grounded_fallback(user_text, grounding_facts),
                    "mode": f"grounded_fallback_after_llm_error:{exc}",
                    "ttft_ms": 0.0,
                    "total_ms": 0.0,
                }

        spoken = clean_for_spoken_jarvis(self._grounded_fallback(user_text, grounding_facts))
        self._history.append({"role": "user", "content": user_text})
        self._history.append({"role": "assistant", "content": spoken})
        return {
            "text": spoken,
            "mode": "grounded_conversational_planner",
            "ttft_ms": 0.5,
            "total_ms": 0.5,
        }

    def interpret_final_result(self, result: FinalResult) -> str:
        """Converts structured OpenJarvis FinalResult into natural spoken JARVIS briefing."""
        facts = {
            "tool": result.tool_name,
            "ok": result.ok,
            "files": [Path(f).name for f in result.files_inspected[:5]],
            "symbols": result.symbols_found[:5],
            "summary": result.summary,
            "agents": result.raw_payload.get("agents"),
            "branch": result.raw_payload.get("git_branch"),
        }
        if self._base_url() is not None:
            out = self.reply(
                user_text="Resuma naturalmente em voz alta o que acabamos de confirmar nesta inspeção, citando o projeto, a branch e 2 ou 3 símbolos reais encontrados.",
                grounding_facts=facts,
            )
            return out["text"]
        if not result.ok:
            return f"Tive um problema nessa consulta: {clean_for_spoken_jarvis(result.summary)}"
        if result.files_inspected:
            top_files = ", ".join(Path(f).name for f in result.files_inspected[:3])
            top_syms = ", ".join(result.symbols_found[:3])
            branch = result.raw_payload.get("git_branch") or "atual"
            return (
                f"Pronto. Concluí a leitura na branch {branch}, passando por {len(result.files_inspected)} ficheiros como "
                f"{top_files}. Os componentes principais ativos ali são {top_syms}."
            )
        return clean_for_spoken_jarvis(result.summary)

    @staticmethod
    def interpret_progress_or_partial(event: ToolProgress | PartialResult) -> str:
        if isinstance(event, PartialResult):
            return clean_for_spoken_jarvis(event.summary)
        names = ", ".join(Path(f).name for f in event.files_inspected[-2:])
        if names:
            return f"Ainda estou examinando {names}; até aqui já mapeei {len(event.symbols_found)} componentes."
        return clean_for_spoken_jarvis(event.summary)

    @staticmethod
    def _grounded_fallback(user_text: str, grounding_facts: Optional[Dict[str, Any]]) -> str:
        low = user_text.lower()
        if grounding_facts:
            if grounding_facts.get("running"):
                files = [Path(f).name for f in (grounding_facts.get("files_sample") or [])[:3]]
                phase = grounding_facts.get("phase") or "em andamento"
                if files:
                    return (
                        f"Sigo trabalhando no projeto {grounding_facts.get('project_name')}. "
                        f"Neste instante estou na etapa {phase} e já li {', '.join(files)}."
                    )
                return f"Já iniciei a verificação em {grounding_facts.get('project_name')}; aguarde só um instante."
            if grounding_facts.get("agents") and any(w in low for w in ("agente", "agentes", "cli", "claude", "codex", "antigravity")):
                inst = ", ".join(grounding_facts["agents"].get("installed") or [])
                unav = ", ".join(grounding_facts["agents"].get("unavailable") or [])
                return f"No ambiente local encontrei {inst} prontos para atuar; indisponíveis no momento: {unav or 'nenhum'}."
        if any(w in low for w in ("boa noite", "bom dia", "olá", "oi ", "ola")):
            return "Tudo certo por aqui. Estou ouvindo você de forma contínua; em que projeto quer focar agora?"
        return "Perfeitamente. Pode seguir falando comigo normalmente; estou acompanhando tudo aqui."
