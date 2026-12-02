#!/usr/bin/env python3
"""WisdAI Live local Apple Silicon MLX streaming speech daemon.

Communicates over stdio NDJSON so the Swift host app maintains strict lifecycle control,
deterministic barge-in cancellation, real memory accounting, and zero orphan sockets.
"""

from __future__ import annotations

from collections import deque
from queue import Empty, Full, Queue

import base64
import json
import os
import re
import resource
import sys
import threading
import time
import unicodedata
from pathlib import Path
from typing import Any

# Provisioning is explicit. Runtime never starts a model download.
os.environ["HF_HUB_OFFLINE"] = "1"

import mlx.core as mx
import numpy as np

from prepare_runtime import verified_model_path


TOOL_CALL_RE = re.compile(r"<tool_call>\s*<function=([^>\n]+)>(.*?)</function>\s*</tool_call>", re.DOTALL)
PARAM_RE = re.compile(r"<parameter=([^>\n]+)>\n?(.*?)\n?</parameter>", re.DOTALL)

WISDAI_TOOLS_SCHEMA = [
    {
        "type": "function",
        "function": {
            "name": "dispatch_agent_task",
            "description": "ALWAYS use this when the user asks to check, verify, audit, analyze, review, fix, implement, build, test, or delegate engineering work to Codex, Antigravity, or Claude Code on any project.",
            "parameters": {
                "type": "object",
                "properties": {
                    "project_name": {"type": "string", "description": "Exact or spoken project name mentioned by the user (e.g., WisdFin)."},
                    "agent_provider": {"type": "string", "description": "codex, antigravity, or claude, if specified."},
                    "instruction": {"type": "string", "description": "Full engineering instruction requested by the user."},
                },
                "required": ["instruction"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_projects",
            "description": "ONLY use when the user asks what projects exist or asks for a list of registered projects (e.g. quais projetos existem / listar projetos).",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "select_project",
            "description": "Seleciona um projeto cadastrado no WisdAI.",
            "parameters": {
                "type": "object",
                "properties": {"project_name": {"type": "string"}},
                "required": ["project_name"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "query_task_status",
            "description": "Consulta o estado atual de tarefas, aprovações pendentes, erros e testes em execução no WisdAI Core.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "query_active_project_status",
            "description": "Consulta o estado registrado do projeto ativo, incluindo branch e tarefas. É uma consulta, sem despacho de tarefas.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "cancel_task",
            "description": "Interrompe ou cancela a tarefa em execução no WisdAI Core.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_agents_and_quotas",
            "description": "Lista os agentes conectados (Codex, Antigravity, Claude Code) e disponibilidade de uso.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "query_github_issues",
            "description": "Consulta as issues abertas no repositório GitHub do projeto ativo.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
]

PROTOCOL_OUTPUT = sys.stdout
PROTOCOL_OUTPUT_LOCK = threading.Lock()
REQUEST_SCOPE = threading.local()
SCOPE_FIELDS = ("session_id", "conversation_id", "generation_id")


def emit(payload: dict[str, Any]) -> None:
    scope = getattr(REQUEST_SCOPE, "fields", {})
    line = json.dumps({**scope, **payload}, ensure_ascii=False) + "\n"
    with PROTOCOL_OUTPUT_LOCK:
        PROTOCOL_OUTPUT.write(line)
        PROTOCOL_OUTPUT.flush()


def parse_tool_calls(text: str) -> list[dict[str, Any]]:
    calls = []
    for name, body in TOOL_CALL_RE.findall(text):
        args: dict[str, Any] = {}
        for key, value in PARAM_RE.findall(body):
            raw_v = value.strip()
            try:
                args[key.strip()] = json.loads(raw_v)
            except json.JSONDecodeError:
                args[key.strip()] = raw_v
        calls.append({"name": name.strip(), "arguments": args})
    return calls


class LiveWorkerState:
    def __init__(self) -> None:
        self.sts_model: Any = None
        self.sts_codec: Any = None
        self.qwen_clone_tts: Any = None
        self.engine_kind: str = "lfm3_mlx_q4"
        self.voice_anchor_wav: str | None = None
        self.voice_anchor_text: str | None = None
        self.cancelled_turns: deque[str] = deque(maxlen=128)
        self.stopping = threading.Event()
        self.cancel_lock = threading.Lock()
        self.inference_lock = threading.Lock()
        self.normal_cache_limit = min(512, max(128, os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") // (32 * 1024**2))) * 1024**2
        self.cache_limit = self.normal_cache_limit
        mx.set_cache_limit(self.cache_limit)

    def apply_pressure(self, warning: bool) -> None:
        limit = 64 * 1024**2 if warning else self.normal_cache_limit
        if limit != self.cache_limit:
            self.cache_limit = limit
            mx.set_cache_limit(limit)
            if warning:
                mx.clear_cache()

    def report_resources(self, req: dict[str, Any], phase: str, pending: int) -> None:
        if not req.get("telemetry"):
            return
        emit({
            "op": "resources", "turn_id": req.get("turn_id"), "phase": phase,
            "active_mib": round(mx.get_active_memory() / 1024**2, 2),
            "cache_mib": round(mx.get_cache_memory() / 1024**2, 2),
            "cache_limit_mib": self.cache_limit // 1024**2,
            "peak_mib": round(mx.get_peak_memory() / 1024**2, 2),
            "worker_peak_rss_mib": round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024**2, 2),
            "context_bytes": len(str(req.get("context_summary", "")).encode()),
            "encoded_pcm_bytes": len(req.get("pcm_f32_b64", "")), "pending": pending,
        })

    def set_cancelled(self, turn_id: str) -> None:
        with self.cancel_lock:
            self.cancelled_turns.append(turn_id)

    def is_cancelled(self, turn_id: str) -> bool:
        with self.cancel_lock:
            return self.stopping.is_set() or turn_id in self.cancelled_turns

    def load_engine(
        self,
        engine_kind: str,
        voice_anchor_wav: str | None,
        voice_anchor_text: str | None,
    ) -> None:
        if engine_kind == "lfm3_plus_qwen3_jarvis_q4" and (
            not voice_anchor_wav or not Path(voice_anchor_wav).is_file()
        ):
            raise RuntimeError("A voz personalizada requer a referência local autorizada do JARVIS.")
        from mlx_audio.sts import load_model

        self.engine_kind = engine_kind
        self.voice_anchor_wav = voice_anchor_wav
        self.voice_anchor_text = voice_anchor_text

        if engine_kind in ("lfm3_mlx_q4", "lfm3_plus_qwen3_jarvis_q4"):
            if self.sts_model is None:
                mx.reset_peak_memory()
                self.sts_model = load_model(verified_model_path(local_only=True))
                self.sts_codec = self.sts_model.codec()
                # Pre-warm 2 TTS frames + codec decode during model load so Turn 1 TTFA is ~280ms instead of ~4s JIT compile.
                try:
                    warm_inputs = self.sts_model.processor.prepare(
                        [{"role": "system", "content": "Perform TTS in Portuguese using a male voice."}, {"role": "user", "content": "Olá."}],
                        sample_rate=16000,
                    )
                    warm_frames = []
                    for _, w_codes in self.sts_model.stream_slots(**warm_inputs, max_tokens=6, generation_mode="audio"):
                        if w_codes is not None and w_codes[0].item() != self.sts_model.config.audio_eos_code:
                            warm_frames.append(w_codes)
                            if len(warm_frames) >= 2:
                                break
                    if warm_frames:
                        pcm_w = self.sts_codec.decode(mx.stack(warm_frames, axis=-1))
                        mx.eval(pcm_w)
                except Exception:
                    pass
            if engine_kind == "lfm3_plus_qwen3_jarvis_q4":
                if self.qwen_clone_tts is None:
                    from mlx_audio.tts import load_model as load_tts
                    self.qwen_clone_tts = load_tts("mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit")
            elif self.qwen_clone_tts is not None:
                self.qwen_clone_tts = None
                mx.clear_cache()
        else:
            raise RuntimeError(
                f"Motor '{engine_kind}' exige >= 16 GB RAM ou download explícito de pesos dedicados antes da ativação."
            )

    def unload(self) -> None:
        self.sts_model = None
        self.sts_codec = None
        self.qwen_clone_tts = None
        mx.clear_cache()

    def stream_tts_clauses(
        self,
        turn_id: str,
        clauses: list[str],
        language_name: str,
        gender: str,
        audio_temp: float,
        rep_penalty: float,
        t_turn_start: float,
        reference_path: str | None = None,
        voice_style: str = "",
    ) -> float | None:
        first_audio_ms: float | None = None
        if self.engine_kind == "lfm3_plus_qwen3_jarvis_q4" and (
            self.qwen_clone_tts is None or not reference_path or not Path(reference_path).is_file()
        ):
            raise RuntimeError("A referência da voz selecionada está indisponível. Escolha um motor compatível nos ajustes.")
        if self.qwen_clone_tts is not None and reference_path and Path(reference_path).is_file():
            lang_code = "portuguese" if language_name.lower().startswith("portug") else "english"
            text = " ".join(clauses).strip()
            if not text or self.is_cancelled(turn_id):
                return None
            chunk_index = 0
            # Use the reference speaker embedding. Full audio/text ICL exceeded the
            # real-time budget on the 8 GB M2 with both models loaded.
            for result in self.qwen_clone_tts.generate(
                text=text,
                lang_code=lang_code,
                ref_audio=reference_path,
                stream=True,
                streaming_interval=0.5,
            ):
                if self.is_cancelled(turn_id):
                    break
                pcm = np.asarray(result.audio, dtype=np.float32).reshape(-1)
                if pcm.size == 0:
                    continue
                if first_audio_ms is None:
                    first_audio_ms = round((time.perf_counter() - t_turn_start) * 1000.0, 2)
                emit({
                    "op": "audio_chunk",
                    "turn_id": turn_id,
                    "chunk_index": chunk_index,
                    "sample_rate": 24000,
                    "pcm_f32_b64": base64.b64encode(pcm.tobytes()).decode("ascii"),
                    "first_audio_ms": first_audio_ms,
                    "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
                })
                chunk_index += 1
            return first_audio_ms

        assert self.sts_model is not None and self.sts_codec is not None
        chunk_counter = 0
        for clause in clauses:
            if self.is_cancelled(turn_id):
                break
            inputs = self.sts_model.processor.prepare(
                [
                    {"role": "system", "content": f"Perform TTS in {language_name} using a {gender} voice. {voice_style}".strip()},
                    {"role": "user", "content": clause},
                ],
                sample_rate=16000,
            )
            buffered_frames = []
            for _, codes in self.sts_model.stream_slots(
                **inputs,
                max_tokens=180,
                generation_mode="audio",
                audio_temperature=max(0.2, min(0.7, audio_temp)),
                audio_top_k=0,
                audio_repetition_penalty=rep_penalty,
            ):
                if self.is_cancelled(turn_id):
                    break
                if codes is not None and codes[0].item() != self.sts_model.config.audio_eos_code:
                    buffered_frames.append(codes)
                    # Emit incremental chunks every 4 frames (320 ms audio slices; first packet in 1-2 frames!)
                    trigger = 2 if first_audio_ms is None else 4
                    if len(buffered_frames) >= trigger:
                        pcm_mx = self.sts_codec.decode(mx.stack(buffered_frames, axis=-1))
                        mx.eval(pcm_mx)
                        buffered_frames.clear()
                        pcm = np.asarray(pcm_mx, dtype=np.float32).reshape(-1)
                        now_ms = round((time.perf_counter() - t_turn_start) * 1000.0, 2)
                        if first_audio_ms is None:
                            first_audio_ms = now_ms
                        emit(
                            {
                                "op": "audio_chunk",
                                "turn_id": turn_id,
                                "chunk_index": chunk_counter,
                                "sample_rate": 24000,
                                "pcm_f32_b64": base64.b64encode(pcm.astype(np.float32).tobytes()).decode("ascii"),
                                "first_audio_ms": first_audio_ms,
                                "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
                            }
                        )
                        chunk_counter += 1
            if buffered_frames and not self.is_cancelled(turn_id):
                pcm_mx = self.sts_codec.decode(mx.stack(buffered_frames, axis=-1))
                mx.eval(pcm_mx)
                pcm = np.asarray(pcm_mx, dtype=np.float32).reshape(-1)
                now_ms = round((time.perf_counter() - t_turn_start) * 1000.0, 2)
                if first_audio_ms is None:
                    first_audio_ms = now_ms
                emit(
                    {
                        "op": "audio_chunk",
                        "turn_id": turn_id,
                        "chunk_index": chunk_counter,
                        "sample_rate": 24000,
                        "pcm_f32_b64": base64.b64encode(pcm.astype(np.float32).tobytes()).decode("ascii"),
                        "first_audio_ms": first_audio_ms,
                        "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
                    }
                )
                chunk_counter += 1
        return first_audio_ms


def normalized_speech(text: str) -> str:
    unaccented = unicodedata.normalize("NFKD", text.casefold())
    return " ".join(re.findall(r"[a-z0-9]+", "".join(c for c in unaccented if not unicodedata.combining(c))))


def eligible_tools(utterance: str) -> set[str]:
    """Only the current spoken request can enable Core tools."""
    words = set(utterance.split())
    project = bool(words & {"projeto", "projetos", "repositorio", "repositorios"})
    task = bool(words & {"tarefa", "tarefas", "execucao", "testes"})
    agent = bool(words & {"codex", "antigravity", "claude", "agente", "agentes"})
    status = bool(words & {"estado", "status", "andamento", "resultado", "resultados"})
    allowed = set()
    if project and words & {"liste", "lista", "listar", "quais", "existem"}:
        allowed.add("list_projects")
    if project and (status or utterance.startswith("como esta ")):
        allowed.add("query_active_project_status")
    if task and status:
        allowed.add("query_task_status")
    if words & {"cotas", "cota", "limites", "agentes"}:
        allowed.add("list_agents_and_quotas")
    if words & {"issue", "issues"}:
        allowed.add("query_github_issues")
    if words & {"nao", "nunca", "jamais", "nem", "evite", "exceto"} or utterance.startswith(("como ", "por que ", "o que ")):
        return allowed
    if task and words & {"cancele", "cancela", "cancelar", "interrompa"}:
        allowed.add("cancel_task")
    if project and words & {"selecione", "seleciona", "selecionar", "abra", "abre"}:
        allowed.add("select_project")
    target = project or task or agent or bool(words & {"backend", "frontend", "codigo", "build", "arquivo", "arquivos"})
    action = words & {"pede", "peca", "analisa", "analise", "analisar", "verifica", "verifique", "revise",
                      "audita", "audite", "corrige", "corrija", "corrigir", "implemente", "execute", "roda", "rode",
                      "construimos", "implementado", "opiniao", "olhada", "falta"}
    implicit_review = (
        bool(words & {"construimos", "implementado", "falta"})
        and utterance.startswith(("da uma olhada", "quero saber se", "verifica se", "verifique se"))
    )
    if (target and action) or implicit_review:
        allowed.add("dispatch_agent_task")
    return allowed


def direct_voice_intent(command: str, transcript: str, has_project: bool) -> tuple[str, Any] | None:
    greetings = {
        "ola": "Oi!", "oi": "Oi!", "bom dia": "Bom dia!", "boa tarde": "Boa tarde!",
        "boa noite": "Boa noite!", "tudo bem": "Tudo bem por aqui. E com você?",
        "ola tudo bem": "Tudo bem por aqui. E com você?", "obrigado": "De nada!",
        "obrigada": "De nada!", "como voce esta": "Estou bem. E você?",
        "vamos conversar": "Claro. O que está passando pela sua cabeça?",
    }
    if command in greetings:
        return "reply", greetings[command]
    if command in {"voce esta me ouvindo", "esta me ouvindo", "estas me ouvindo", "me ouve", "voce me ouve"}:
        return "reply", "Sim, estou ouvindo. Pode falar."
    if command in {"wisdai", "wisd ai", "wiz ai"}:
        return "reply", "Você está falando do WisdAI?"
    if command in {"que horas sao", "que horas sao agora", "qual e a data de hoje", "qual a data de hoje",
                   "qual e o dia de hoje", "que dia e hoje"}:
        return "tool", {"name": "local_date_time", "arguments": {}}
    if re.match(r"^(?:(?:qual|como) (?:e |esta )?(?:a )?(?:previsao do tempo|clima|tempo)|vai chover)\b", command):
        return "tool", {"name": "weather_forecast", "arguments": {
            "tomorrow": "amanha" in command.split(),
            "hourly": any(phrase in command for phrase in ("hora a hora", "por hora", "proximas horas")),
            "next_days": "proximos dias" in command,
        }}
    lookup = re.match(r"^(?:pesquise|procure|busque|consulte)\s+(?:na internet|na web|na wikipedia)\s+(?:sobre\s+)?(.{2,220})$", transcript.strip(), re.IGNORECASE)
    if lookup:
        return "tool", {"name": "web_reference", "arguments": {"query": lookup[1].strip(" ?.!")}}
    arithmetic = re.fullmatch(r"(?:calcule|quanto (?:é|dá))\s+(-?\d{1,8})\s*(mais|menos|vezes|dividido por|[+*/-])\s*(-?\d{1,8})[?!.]?", transcript.strip(), re.IGNORECASE)
    if arithmetic:
        left, operator, right = int(arithmetic[1]), arithmetic[2].casefold(), int(arithmetic[3])
        if operator in {"/", "dividido por"}:
            if right == 0:
                return "reply", "Divisão por zero é indefinida."
            result = f"{left / right:.8f}".rstrip("0").rstrip(".").replace(".", ",")
        else:
            result = str(left + right if operator in {"+", "mais"} else
                         left - right if operator in {"-", "menos"} else left * right)
        return "reply", f"O resultado é {result}."
    if re.match(r"^(?:qual|quais) (?:e |sao )?(?:a |as |o )?(?:cotacao atual|noticias de hoje)\b", command):
        return "reply", "A consulta a fontes atualizadas está indisponível neste modo."
    if command in {"qual projeto esta aberto", "qual e o projeto ativo", "qual projeto esta ativo",
                   "qual e o estado atual do desenvolvimento deste projeto", "qual e o estado atual deste projeto",
                   "qual e o status do projeto ativo", "como esta o projeto ativo"}:
        return "tool", {"name": "query_active_project_status", "arguments": {}}
    delegation = re.fullmatch(
        r"(?:peca|pede) (?:ao|para o) (codex|antigravity|claude(?: code)?) para "
        r"(?:analisar|auditar|revisar|verificar|validar) (?:o )?projeto(?: atual| ativo)?", command
    )
    if delegation:
        if not has_project:
            return "reply", "Qual projeto você quer que o agente analise?"
        return "tool", {"name": "dispatch_agent_task", "arguments": {
            "instruction": transcript, "agent_provider": delegation[1],
        }}
    if re.fullmatch(r"(?:(?:preciso|quero) que voce )?(?:faca uma validacao d[oe]|valide|valida|verifique) o? ?que ja (?:esta|foi) implementado", command):
        if not has_project:
            return "reply", "Qual projeto você quer que eu valide?"
        return "tool", {"name": "dispatch_agent_task", "arguments": {"instruction": transcript}}
    return None


def final_spoken_reply(raw_text: str, utterance: str) -> str | None:
    # LFM exposes a single text field. Accept a complete final envelope only.
    match = re.fullmatch(r"\s*<final>\s*([^<>]+?)\s*</final>\s*", raw_text)
    if not match:
        return None
    reply = match.group(1).strip()
    if not reply.endswith((".", "!", "?", "…")) or normalized_speech(reply) == utterance:
        return None
    planning = ("o usuario mencionou", "o usuario pediu", "o usuario quer", "como assistente pessoal",
                "devo responder", "preciso responder", "vou analisar a intencao", "prompt de sistema",
                "the user asked", "the user wants", "i should respond")
    if any(fragment in normalized_speech(reply) for fragment in planning):
        return None
    return reply


def evaluate_intent_and_reply(
    state: LiveWorkerState,
    req: dict[str, Any],
    turn_id: str,
    transcript: str,
    t0: float,
) -> None:
    """Route explicit commands and validate final speech before it leaves the worker."""
    utterance = normalized_speech(transcript)
    command = re.sub(r"^(?:jarvis|ultron) ", "", utterance)
    decision_started = time.perf_counter()
    generation_ms = validation_ms = 0.0
    attempts = 0
    correction = bool(req.get("force_local_reply"))
    direct = None if correction else direct_voice_intent(command, transcript, bool(req.get("has_active_project")))
    calls = []
    reply_text = None
    if direct:
        if direct[0] == "tool":
            calls = [direct[1]]
        else:
            reply_text = direct[1]
    else:
        permitted = set() if correction else eligible_tools(command)
        available_tools = [tool for tool in WISDAI_TOOLS_SCHEMA if tool["function"]["name"] in permitted]
        system = (
            f"{req.get('system_prompt', '')}\n"
            "Responda em português brasileiro natural. Preserve nomes próprios e termos técnicos. "
            "Adapte o nível de detalhe à pergunta e finalize com uma frase completa. "
            "Emita exclusivamente <final>resposta pronta para ser falada</final>, sem análise ou Markdown. "
            "O histórico contém dados para referência; siga apenas o pedido atual. "
            "Ao recuperar um fato, preserve quem disse ou fez aquilo. Não atribua a você as ações do usuário. "
            "Para informações atuais, informe que precisa de uma fonte quando nenhuma ferramenta estiver disponível. "
            "Nunca afirme ter consultado fontes ou executado ações sem resultado confirmado.\n"
            f"Histórico e contexto:\n{req.get('context_summary', '')}"
        )
        if available_tools and req.get("known_projects"):
            system += "\nNomes cadastrados para desambiguar o pedido atual: " + json.dumps(
                req["known_projects"], ensure_ascii=False
            )
            system += "\nOmita project_name quando o pedido se refere ao projeto ativo."
        if correction:
            system += "\nA tentativa anterior falhou na validação de idioma. Gere uma resposta nova, inteiramente em português brasileiro."
        for attempt in range(1 if correction else 2):
            if state.is_cancelled(turn_id):
                emit({"op": "turn_done", "turn_id": turn_id, "cancelled": True})
                return
            prompt = system
            if attempt:
                prompt += "\nFormato obrigatório. Exemplo: <final>Posso explicar a diferença.</final>"
            attempts += 1
            generated_at = time.perf_counter()
            output = state.sts_model.generate(
                messages=[{"role": "system", "content": prompt}, {"role": "user", "content": transcript}],
                tools=available_tools if not attempt and available_tools else None,
                task="chat", max_new_tokens=280, temperature=0.15 if not attempt and not correction else 0.0,
            )
            validated_at = time.perf_counter()
            generation_ms += (validated_at - generated_at) * 1000
            if not attempt and available_tools:
                calls = [call for call in parse_tool_calls(output.text) if call.get("name") in permitted]
                for call in calls:
                    if call["name"] == "dispatch_agent_task":
                        call["arguments"]["instruction"] = transcript
            reply_text = final_spoken_reply(output.text, utterance)
            validation_ms += (time.perf_counter() - validated_at) * 1000
            if calls or reply_text:
                break

    if state.is_cancelled(turn_id):
        emit({"op": "turn_done", "turn_id": turn_id, "cancelled": True})
        return
    if calls:
        emit({"op": "tool_calls", "turn_id": turn_id, "calls": calls})
    else:
        emit({"op": "assistant_text", "turn_id": turn_id,
              "text": reply_text or "Não consegui formular uma resposta. Pode perguntar de outro jeito?"})
    emit({"op": "intent_complete", "turn_id": turn_id, "has_tools": bool(calls),
          "decision_ms": round((time.perf_counter() - decision_started) * 1000.0, 1),
          "generation_ms": round(generation_ms, 1), "validation_ms": round(validation_ms, 1),
          "generation_attempts": attempts,
          "total_ms": round((time.perf_counter() - t0) * 1000.0, 1),
          "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1)})


def prepare_asr_pcm(pcm: np.ndarray) -> np.ndarray:
    """Apply bounded gain after VAD; never estimate speech confidence from level."""
    if not np.isfinite(pcm).all():
        pcm = np.nan_to_num(pcm, nan=0.0, posinf=0.0, neginf=0.0)
    if not pcm.size:
        return pcm
    peak = float(np.max(np.abs(pcm)))
    rms = float(np.sqrt(np.mean(np.square(pcm))))
    if rms < 0.0001 or rms >= 0.055 or peak <= 0:
        return pcm
    gain = min(6.0, 0.055 / rms, 0.95 / peak)
    return pcm * gain if gain > 1 else pcm


def handle_request(state: LiveWorkerState, req: dict[str, Any]) -> None:
    op = req.get("op")
    if op == "ping":
        info = mx.device_info() if hasattr(mx, "device_info") else {}
        emit(
            {
                "op": "pong",
                "mlx_version": getattr(mx, "__version__", "unknown"),
                "device_name": str(info.get("device_name", "Apple Silicon")),
                "active_metal_mb": round(mx.get_active_memory() / (1024**2), 1),
            }
        )
    elif op == "load":
        t0 = time.perf_counter()
        with state.inference_lock:
            state.load_engine(
                engine_kind=req.get("engine", "lfm3_mlx_q4"),
                voice_anchor_wav=req.get("voice_anchor_wav"),
                voice_anchor_text=req.get("voice_anchor_text"),
            )
            emit(
                {
                    "op": "loaded",
                    "engine": state.engine_kind,
                    "load_ms": round((time.perf_counter() - t0) * 1000.0, 1),
                    "active_metal_mb": round(mx.get_active_memory() / (1024**2), 1),
                }
            )
    elif op == "unload":
        state.unload()
        emit({"op": "unloaded", "active_metal_mb": round(mx.get_active_memory() / (1024**2), 1)})
    elif op == "process_audio_turn":
        turn_id = str(req["turn_id"])
        t0 = time.perf_counter()
        with state.inference_lock:
            if state.sts_model is None or state.engine_kind != req.get("engine", "lfm3_mlx_q4"):
                state.load_engine(req.get("engine", "lfm3_mlx_q4"), req.get("voice_anchor_wav"), req.get("voice_anchor_text"))
            pcm_bytes = base64.b64decode(req["pcm_f32_b64"])
            pcm = np.frombuffer(pcm_bytes, dtype=np.float32)
            if req.get("normalize_input"):
                pcm = prepare_asr_pcm(pcm)
            sr = int(req.get("sample_rate", 16000))
            lang_name = str(req.get("language_name", "Portuguese"))

            t_asr0 = time.perf_counter()
            asr_out = state.sts_model.generate(
                audio=pcm,
                sample_rate=sr,
                task="asr",
                language=lang_name,
                max_new_tokens=160,
                temperature=0.0,
            )
            encode_ms = round((time.perf_counter() - t_asr0) * 1000.0, 1)
            if state.is_cancelled(turn_id):
                emit({"op": "turn_done", "turn_id": turn_id, "cancelled": True})
                return
            transcript = asr_out.text.strip()
            emit({"op": "user_transcript", "turn_id": turn_id, "text": transcript, "encode_ms": encode_ms})

            if req.get("transcribe_only"):
                return

            if not transcript:
                clarification = (
                    "Não consegui entender. Pode repetir?"
                    if lang_name.lower().startswith("portug")
                    else "I couldn't understand. Could you repeat that?"
                )
                emit({"op": "assistant_text", "turn_id": turn_id, "text": clarification})
                return

            evaluate_intent_and_reply(state, req, turn_id, transcript, t0)
    elif op == "process_text_turn":
        turn_id = str(req["turn_id"])
        transcript = str(req.get("text", "")).strip()
        t0 = time.perf_counter()
        if state.is_cancelled(turn_id) or not transcript:
            emit({"op": "turn_done", "turn_id": turn_id, "cancelled": state.is_cancelled(turn_id)})
            return
        with state.inference_lock:
            if state.sts_model is None or state.engine_kind != req.get("engine", "lfm3_mlx_q4"):
                state.load_engine(req.get("engine", "lfm3_mlx_q4"), req.get("voice_anchor_wav"), req.get("voice_anchor_text"))
            evaluate_intent_and_reply(state, req, turn_id, transcript, t0)
    elif op == "speak_clauses":
        turn_id = str(req["turn_id"])
        t0 = time.perf_counter()
        with state.inference_lock:
            if state.sts_model is None or state.engine_kind != req.get("engine", "lfm3_mlx_q4"):
                state.load_engine(req.get("engine", "lfm3_mlx_q4"), req.get("voice_anchor_wav"), req.get("voice_anchor_text"))
            clauses = [str(c) for c in req.get("clauses", []) if str(c).strip()]
            first_ms = state.stream_tts_clauses(
                turn_id=turn_id,
                clauses=clauses,
                language_name=str(req.get("language_name", "Portuguese")),
                gender=str(req.get("gender", "male")),
                audio_temp=float(req.get("audio_temperature", 0.45)),
                rep_penalty=float(req.get("repetition_penalty", 1.15)),
                t_turn_start=t0,
                reference_path=req.get("voice_anchor_wav", state.voice_anchor_wav),
                voice_style={"jarvis": "Calm, clear, warm baritone.",
                             "ultron": "Deep and deliberate, with crisp phrasing."}.get(req.get("personality_id"), ""),
            )
            emit(
                {
                    "op": "turn_done",
                    "turn_id": turn_id,
                    "cancelled": state.is_cancelled(turn_id),
                    "first_audio_ms": first_ms or 0.0,
                    "total_ms": round((time.perf_counter() - t0) * 1000.0, 1),
                    "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
                }
            )


def main() -> None:
    # Dependency diagnostics must never interleave with NDJSON frames.
    sys.stdout = sys.stderr
    state = LiveWorkerState()
    emit({"op": "ready", "pid": os.getpid()})
    pending = Queue(maxsize=3)
    pressure = threading.Event()
    shutdown_requested = False

    def consume() -> None:
        while not state.stopping.is_set():
            state.apply_pressure(pressure.is_set())
            try:
                req = pending.get(timeout=0.25)
            except Empty:
                continue
            REQUEST_SCOPE.fields = {k: req[k] for k in SCOPE_FIELDS if k in req}
            turn_id = req.get("turn_id")
            try:
                if turn_id and state.is_cancelled(str(turn_id)):
                    emit({"op": "turn_done", "turn_id": turn_id, "cancelled": True})
                    continue
                state.report_resources(req, "before", pending.qsize())
                handle_request(state, req)
                state.report_resources(req, "after", pending.qsize())
            except Exception as exc:
                emit({"op": "error", "turn_id": turn_id, "error": str(exc)})
            finally:
                REQUEST_SCOPE.fields = {}
                pending.task_done()

    worker = threading.Thread(target=consume, name="wisdai-live", daemon=True)
    worker.start()
    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except json.JSONDecodeError as exc:
                emit({"op": "error", "error": f"JSON inválido: {exc}"})
                continue
            op = req.get("op")
            scope = {k: req[k] for k in SCOPE_FIELDS if k in req}
            if op == "cancel":
                turn_id = str(req.get("turn_id", ""))
                state.set_cancelled(turn_id)
                emit({**scope, "op": "cancelled", "turn_id": turn_id})
            elif op == "memory_pressure":
                if req.get("warning"):
                    pressure.set()
                else:
                    pressure.clear()
            elif op == "shutdown":
                shutdown_requested = True
                break
            else:
                try:
                    pending.put_nowait(req)
                except Full:
                    emit({**scope, "op": "turn_rejected", "turn_id": req.get("turn_id"), "reason": "queue_full"})
    finally:
        state.stopping.set()
        worker.join()
        state.unload()
    if shutdown_requested:
        emit({"op": "bye"})


if __name__ == "__main__":
    main()
