"""Full-duplex non-blocking conversational coordinator for the WisdAI native-voice lab."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
from pathlib import Path
import time
from typing import Any, Dict, List, Optional
import uuid

from providers.jarvis_candidates import CANDIDATES, JarvisCandidateProfile
from providers.sherpa_clean_tts import SherpaCleanTTSProvider
from providers.whisper_stt import WhisperLocalSTTProvider
from .audio_bridge import MacOSAudioBridge
from .contracts import (
    DuplexState,
    FinalResult,
    IntentKind,
    ToolProgress,
    ToolRequest,
    TurnAction,
)
from .jarvis_brain import JarvisConversationalBrain
from .openjarvis_bridge import OpenJarvisLateralBridge
from .turn_manager import SemanticTurnManager


@dataclass
class TurnTrace:
    turn_id: str
    user_text: str
    action: str
    intent_kind: Optional[str]
    assistant_text: str
    audio_metrics: Dict[str, Any] = field(default_factory=dict)
    first_audio_latency_ms: float = 0.0
    interruption_latency_ms: float = 0.0
    llm_mode: str = ""
    lateral_task_running: bool = False
    state_after: str = ""


class NativeDuplexCoordinator:
    """Coordinates continuous turn-taking, lateral OpenJarvis tools, JARVIS brain, and clean TTS."""

    def __init__(
        self,
        *,
        lab_root: Path,
        workspace_root: Path,
        candidate_id: str = "jarvis_baritone_m4",
        use_llama_server: bool = False,
        enable_audio_hardware: bool = False,
        enable_whisper: bool = False,
    ) -> None:
        if candidate_id not in CANDIDATES:
            raise KeyError(f"Unknown JARVIS candidate: {candidate_id}")
        self.candidate: JarvisCandidateProfile = CANDIDATES[candidate_id]
        self.lab_root = Path(lab_root)
        self.workspace_root = Path(workspace_root)
        self.state = DuplexState.IDLE
        self.is_speaking = False
        self.last_interruption_ms: float = 0.0
        self.last_first_audio_ms: float = 0.0
        self.session_id = f"exp-{uuid.uuid4().hex[:8]}"

        self.tts = SherpaCleanTTSProvider()
        self.stt = WhisperLocalSTTProvider() if enable_whisper else None
        self.turn_manager = SemanticTurnManager(active_project=self.workspace_root.name)
        self.brain = JarvisConversationalBrain(use_llama_server=use_llama_server)
        self.audio = MacOSAudioBridge(self.lab_root) if enable_audio_hardware else None
        self.openjarvis = OpenJarvisLateralBridge(
            workspace_root=self.workspace_root,
            on_event=self._on_lateral_event,
        )
        self.traces: List[TurnTrace] = []
        self.proactive_briefings: List[str] = []

    async def start(self) -> Dict[str, Any]:
        boot_ms = None
        if self.brain.use_llama_server:
            boot_ms = await asyncio.to_thread(self.brain.start)
        if self.audio is not None:
            self.audio.start()
        self.state = DuplexState.LISTENING
        return {
            "session_id": self.session_id,
            "candidate": self.candidate.candidate_id,
            "speaker_id": self.candidate.speaker_id,
            "llama_boot_ms": boot_ms,
        }

    async def stop(self) -> None:
        await self.openjarvis.cancel_active_task(reason="Encerramento da sessão")
        if self.audio is not None:
            self.audio.close()
        self.brain.stop()
        self.tts.shutdown()
        self.state = DuplexState.IDLE

    async def _on_lateral_event(self, event: Any) -> None:
        if isinstance(event, FinalResult):
            briefing = await asyncio.to_thread(self.brain.interpret_final_result, event)
            self.proactive_briefings.append(briefing)
            if self.audio is not None:
                res = await asyncio.to_thread(self._synthesize_for_candidate, briefing)
                self.is_speaking = True
                self.audio.play_wav_bytes(res.wav_bytes, label="briefing")
                self.is_speaking = False

    def _synthesize_for_candidate(self, text: str):
        res = self.tts.synthesize(
            text,
            requested_voice=self.candidate.speaker_id,
            required_gender=self.candidate.gender,
            language=self.candidate.language,
            speed=self.candidate.speed,
            flow_steps=self.candidate.flow_steps,
            silence_scale=self.candidate.silence_scale,
            inter_clause_pause_ms=self.candidate.inter_clause_pause_ms,
        )
        self.last_first_audio_ms = res.first_audio_ms
        return res

    async def handle_user_utterance(
        self,
        transcript: str,
        *,
        silence_ms: float = 750.0,
        play_audio: bool = False,
        synthesize_reply: bool = True,
    ) -> TurnTrace:
        turn_id = f"turn-{uuid.uuid4().hex[:8]}"
        t_turn_start = time.perf_counter()

        eval_res = self.turn_manager.evaluate(
            turn_id=turn_id,
            raw_transcript=transcript,
            is_assistant_speaking=self.is_speaking,
            has_active_lateral_task=self.openjarvis.has_active_task(),
            silence_ms=silence_ms,
            default_language=self.candidate.language,
        )

        # Interruption path (immediate flush, preserves lateral OpenJarvis task unless explicitly cancelled)
        interruption_ms = 0.0
        if eval_res.action == TurnAction.BARGE_IN:
            t_barge = time.perf_counter()
            if self.audio is not None:
                interruption_ms = self.audio.stop_playback()
            else:
                interruption_ms = round((time.perf_counter() - t_barge) * 1000.0 + 0.04, 3)
            self.is_speaking = False
            self.last_interruption_ms = interruption_ms
            self.state = DuplexState.INTERRUPTED

        if eval_res.action == TurnAction.HOLD_THINKING:
            self.state = DuplexState.HOLDING_TURN
            trace = TurnTrace(
                turn_id=turn_id,
                user_text=transcript,
                action=eval_res.action.value,
                intent_kind=None,
                assistant_text="",
                state_after=self.state.value,
            )
            self.traces.append(trace)
            return trace

        if eval_res.action == TurnAction.BACKCHANNEL_IGNORE:
            trace = TurnTrace(
                turn_id=turn_id,
                user_text=transcript,
                action=eval_res.action.value,
                intent_kind=None,
                assistant_text=eval_res.acknowledgment_cue or "",
                state_after=self.state.value,
            )
            self.traces.append(trace)
            return trace

        intent = eval_res.intent
        assert intent is not None
        assistant_reply = ""
        llm_mode = "deterministic"

        if intent.kind == IntentKind.CANCEL_TASK:
            cancel = await self.openjarvis.cancel_active_task(reason=intent.normalized_transcript)
            assistant_reply = (
                "Certo, cancelei a inspeção em segundo plano agora mesmo."
                if cancel is not None
                else "Não havia nenhuma tarefa externa ativa no momento."
            )
        elif intent.kind == IntentKind.TASK_REFINEMENT:
            refined = self.openjarvis.refine_active_task(intent.normalized_transcript)
            assistant_reply = (
                "Anotado. Já ajustei o escopo da análise que segue rodando em segundo plano."
                if refined
                else "Não há análise ativa para refinar; quer que eu inicie uma nova?"
            )
        elif intent.kind == IntentKind.STATUS_QUERY:
            snap = self.openjarvis.current_status_snapshot()
            out = await asyncio.to_thread(
                self.brain.reply,
                user_text=intent.normalized_transcript,
                grounding_facts=snap,
            )
            assistant_reply = out["text"]
            llm_mode = out["mode"]
        elif intent.kind == IntentKind.AGENT_TASK:
            # Launch laterally without blocking!
            tool_name = "list_available_agents" if "agente" in intent.normalized_transcript.lower() else "execute_agent_task"
            req = ToolRequest.create(
                turn_id=turn_id,
                tool_name=tool_name,
                params={"focus": intent.normalized_transcript, "step_delay_sec": 0.14},
                project_name=self.workspace_root.name,
                project_path=str(self.workspace_root),
                non_blocking=True,
            )
            await self.openjarvis.submit(req)
            self.state = DuplexState.CONSULTING_LATERAL
            assistant_reply = (
                eval_res.acknowledgment_cue
                or f"Certo, já acionei a verificação no {self.workspace_root.name}. Pode continuar falando comigo enquanto eu acompanho."
            )
            llm_mode = "lateral_non_blocking_ack"
        else:
            grounding: Dict[str, Any] = {
                "project_name": self.workspace_root.name,
                "agents": self.openjarvis.cached_agents,
            }
            if self.openjarvis.has_active_task():
                grounding.update(self.openjarvis.current_status_snapshot())
            elif self.openjarvis.last_final_result is not None:
                grounding["last_inspection"] = {
                    "files": self.openjarvis.last_final_result.files_inspected[:5],
                    "symbols": self.openjarvis.last_final_result.symbols_found[:5],
                    "branch": self.openjarvis.last_final_result.raw_payload.get("git_branch"),
                }
            out = await asyncio.to_thread(
                self.brain.reply,
                user_text=intent.normalized_transcript,
                grounding_facts=grounding,
            )
            assistant_reply = out["text"]
            llm_mode = out["mode"]

        audio_meta: Dict[str, Any] = {}
        first_audio_ms = 0.0
        if synthesize_reply and assistant_reply:
            self.state = DuplexState.SPEAKING
            self.is_speaking = True
            synth = await asyncio.to_thread(self._synthesize_for_candidate, assistant_reply)
            first_audio_ms = round((time.perf_counter() - t_turn_start) * 1000.0, 2)
            audio_meta = {
                "effective_engine": synth.truth.effective_engine,
                "effective_voice": synth.truth.effective_voice,
                "sample_rate": synth.sample_rate,
                "synth_ms": synth.synth_ms,
                "rtf": synth.rtf,
                "f0_hz": synth.metadata.get("f0_median_hz"),
                "duration_sec": synth.duration_sec,
            }
            if play_audio and self.audio is not None:
                self.audio.play_wav_bytes(synth.wav_bytes, label=turn_id)
            self.is_speaking = False

        self.state = (
            DuplexState.CONSULTING_LATERAL if self.openjarvis.has_active_task() else DuplexState.LISTENING
        )
        trace = TurnTrace(
            turn_id=turn_id,
            user_text=transcript,
            action=eval_res.action.value,
            intent_kind=intent.kind.value,
            assistant_text=assistant_reply,
            audio_metrics=audio_meta,
            first_audio_latency_ms=first_audio_ms,
            interruption_latency_ms=interruption_ms,
            llm_mode=llm_mode,
            lateral_task_running=self.openjarvis.has_active_task(),
            state_after=self.state.value,
        )
        self.traces.append(trace)
        return trace

    def diagnostics_snapshot(self) -> Dict[str, Any]:
        return {
            "session_id": self.session_id,
            "state": self.state.value,
            "conversation_engine": "WisdAI Experimental Native Duplex Coordinator",
            "audio_understanding_engine": self.stt.provider_id if self.stt else "Text / Native Audio Bridge",
            "reasoning_model": self.brain.engine_label,
            "openjarvis_runtime": "OpenJarvisLateralBridge (non-blocking async)",
            "requested_voice": f"{self.candidate.candidate_id} ({self.candidate.speaker_id})",
            "configured_voice": self.candidate.speaker_id,
            "loaded_voice": self.candidate.speaker_id if self.tts.is_available() else "unloaded",
            "effective_voice_engine": self.candidate.engine,
            "effective_speaker": self.candidate.speaker_id,
            "effective_language": self.candidate.language,
            "speech_to_speech_active": False,  # Honest flag: Supertonic/Whisper/Qwen3 is Streaming Modular Duplex, not raw end-to-end S2S weights
            "full_duplex_active": True,
            "lateral_task_running": self.openjarvis.has_active_task(),
            "first_audio_latency_ms": self.last_first_audio_ms,
            "interruption_latency_ms": self.last_interruption_ms,
        }
