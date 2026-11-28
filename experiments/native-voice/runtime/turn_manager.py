"""Semantic turn-taking, hesitation hold, backchanneling, and contextual barge-in."""

from __future__ import annotations

import re
import unicodedata
from typing import Optional

from .contracts import (
    ConversationalIntent,
    IntentKind,
    TurnAction,
    TurnEvaluation,
)

_MICRO_BACKCHANNELS = {
    "ok",
    "okay",
    "certo",
    "entendi",
    "aham",
    "uhum",
    "sim",
    "beleza",
    "tudo bem",
    "perfeito",
    "got it",
    "right",
    "sure",
    "yes",
}

_THINKING_HOLD_SUFFIXES = (
    "entao...",
    "entao",
    "tipo...",
    "tipo",
    "deixa eu ver",
    "pera",
    "espera",
    "calma",
    "um segundo",
    "bom...",
    "assim...",
    "e...",
    "mas...",
    "porque...",
    "wait",
    "let me see",
    "well...",
)

_CANCEL_PATTERNS = (
    re.compile(r"\b(cancela|cancele|abortar|aborta|para a tarefa|pare a tarefa|encerrar tarefa)\b", re.I),
    re.compile(r"\b(cancel task|abort task|stop the task)\b", re.I),
)

_STATUS_PATTERNS = (
    re.compile(r"\b(como esta|como tá|andamento|progresso|status|o que ja|quais arquivos|quanto falta|ja terminou)\b", re.I),
    re.compile(r"\b(status|progress|how is it going|which files|done yet)\b", re.I),
)

_AGENT_TASK_PATTERNS = (
    re.compile(r"\b(audita|auditar|auditoria|analise|analisar|inspecione|inspecionar|leia|ler|verifique|verificar|refatore|implemente|corrija|corrigir|rode os testes|execute)\b", re.I),
    re.compile(r"\b(audit|analyze|inspect|read the codebase|refactor|fix|implement|run tests)\b", re.I),
)

_REFINEMENT_PATTERNS = (
    re.compile(r"\b(foca tambem|foca também|inclua|adiciona|adicione|verifica tambem|verifica também|lembra de|nao esquece)\b", re.I),
    re.compile(r"\b(also check|focus on|additionally|include)\b", re.I),
)

_BRAND_NORMALIZATIONS = (
    (re.compile(r"\b(?:whit\s*meet|wease\s*mite|wiz\s*meet|uísd\s*mit|wisd\s*meet)\b", re.I), "WisdMeet"),
    (re.compile(r"\b(?:wis\s*day|wiz\s*ai|wis\s*dai|uísd\s*êi\s*ai|wisd\s*ai)\b", re.I), "WisdAI"),
    (re.compile(r"\b(?:anti\s*gravity|antigravity)\b", re.I), "Antigravity"),
    (re.compile(r"\b(?:cloud\s*code|claude\s*code)\b", re.I), "Claude Code"),
    (re.compile(r"\b(?:codex|códex)\b", re.I), "Codex"),
)


def _strip_accents(text: str) -> str:
    nfkd = unicodedata.normalize("NFKD", text)
    return "".join(ch for ch in nfkd if not unicodedata.combining(ch))


def normalize_domain_terms(text: str) -> str:
    out = " ".join((text or "").strip().split())
    for rx, replacement in _BRAND_NORMALIZATIONS:
        out = rx.sub(replacement, out)
    return out


def infer_language(text: str, default: str = "pt-BR") -> str:
    low = f" {(text or '').lower()} "
    en_markers = (" the ", " please ", " audit ", " check ", " status ", " hello ", " good evening", " what is ")
    pt_markers = (" não", " nao", " você", " voce", " projeto", " código", " codigo", " olá", " ola", " como ", " faz", " agora")
    en_score = sum(1 for m in en_markers if m in low) + sum(1 for m in ("ç", "ã", "õ", "á", "é", "í", "ó", "ú") if False)
    pt_score = sum(1 for m in pt_markers if m in low) + (2 if any(ch in low for ch in "çãõáéíóúêô") else 0)
    if en_score > pt_score and en_score >= 1:
        return "en"
    return default


class SemanticTurnManager:
    """Evaluates user utterance fragments in full-duplex mode."""

    def __init__(self, *, active_project: Optional[str] = None) -> None:
        self.active_project = active_project

    def evaluate(
        self,
        *,
        turn_id: str,
        raw_transcript: str,
        is_assistant_speaking: bool,
        has_active_lateral_task: bool,
        silence_ms: float = 700.0,
        default_language: str = "pt-BR",
    ) -> TurnEvaluation:
        normalized = normalize_domain_terms(raw_transcript)
        if not normalized:
            return TurnEvaluation(action=TurnAction.BACKCHANNEL_IGNORE, reason="empty_transcript")

        plain = _strip_accents(normalized).lower().strip(" .,!?;:")
        words = plain.split()

        # Pure micro-backchannels while assistant is speaking or idle should NOT cause awkward resets
        if plain in _MICRO_BACKCHANNELS:
            if is_assistant_speaking:
                return TurnEvaluation(
                    action=TurnAction.BACKCHANNEL_IGNORE,
                    reason=f"micro_backchannel_during_speech:{plain}",
                )
            return TurnEvaluation(
                action=TurnAction.BACKCHANNEL_IGNORE,
                reason=f"micro_backchannel_ack:{plain}",
                acknowledgment_cue="Perfeitamente.",
            )

        # User wants to interrupt ongoing assistant speech with meaningful speech
        if is_assistant_speaking and len(words) >= 2:
            kind = self._classify_intent_kind(normalized, has_active_lateral_task)
            intent = ConversationalIntent(
                turn_id=turn_id,
                raw_transcript=raw_transcript,
                normalized_transcript=normalized,
                kind=kind,
                language=infer_language(normalized, default=default_language),
                target_project=self.active_project,
                requires_lateral_tool=(kind != IntentKind.CONVERSATION),
            )
            return TurnEvaluation(
                action=TurnAction.BARGE_IN,
                reason="substantive_user_speech_during_tts",
                intent=intent,
            )

        # Hold-to-think detection when silence window is still short and utterance trails off
        if silence_ms < 1200 and any(plain.endswith(sfx) or plain == sfx.strip(".") for sfx in _THINKING_HOLD_SUFFIXES):
            return TurnEvaluation(
                action=TurnAction.HOLD_THINKING,
                reason="trailing_hesitation_or_incomplete_clause",
                recommended_hold_ms=950,
            )

        kind = self._classify_intent_kind(normalized, has_active_lateral_task)
        intent = ConversationalIntent(
            turn_id=turn_id,
            raw_transcript=raw_transcript,
            normalized_transcript=normalized,
            kind=kind,
            language=infer_language(normalized, default=default_language),
            target_project=self.active_project,
            requires_lateral_tool=(kind != IntentKind.CONVERSATION),
        )
        return TurnEvaluation(
            action=TurnAction.COMPLETED_TURN,
            reason=f"classified:{kind.value}",
            intent=intent,
            acknowledgment_cue=self._choose_active_listening_cue(intent),
        )

    def _classify_intent_kind(self, text: str, has_active_lateral_task: bool) -> IntentKind:
        if any(rx.search(text) for rx in _CANCEL_PATTERNS):
            return IntentKind.CANCEL_TASK
        if has_active_lateral_task and any(rx.search(text) for rx in _STATUS_PATTERNS):
            return IntentKind.STATUS_QUERY
        if has_active_lateral_task and any(rx.search(text) for rx in _REFINEMENT_PATTERNS):
            return IntentKind.TASK_REFINEMENT
        if any(rx.search(text) for rx in _AGENT_TASK_PATTERNS):
            return IntentKind.AGENT_TASK
        if any(rx.search(text) for rx in _STATUS_PATTERNS):
            return IntentKind.STATUS_QUERY
        return IntentKind.CONVERSATION

    @staticmethod
    def _choose_active_listening_cue(intent: ConversationalIntent) -> Optional[str]:
        if intent.kind == IntentKind.AGENT_TASK:
            return "Entendido, já estou verificando em segundo plano."
        if intent.kind == IntentKind.TASK_REFINEMENT:
            return "Certo, vou acrescentar esse ponto à análise."
        if intent.kind == IntentKind.CANCEL_TASK:
            return "Certo, interrompendo a execução agora."
        return None
