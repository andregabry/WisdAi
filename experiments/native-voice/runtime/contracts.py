"""Explicit structured contracts between Conversational Layer and OpenJarvis Agentic Core."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from enum import Enum
import time
import uuid
from typing import Any, Dict, List, Optional


class DuplexState(str, Enum):
    IDLE = "idle"
    LISTENING = "listening"
    HOLDING_TURN = "holding_turn"
    SPEAKING = "speaking"
    CONSULTING_LATERAL = "consulting_lateral"
    INTERRUPTED = "interrupted"
    ERROR = "error"


class TurnAction(str, Enum):
    COMPLETED_TURN = "completed_turn"
    HOLD_THINKING = "hold_thinking"
    BACKCHANNEL_IGNORE = "backchannel_ignore"
    BARGE_IN = "barge_in"


class IntentKind(str, Enum):
    CONVERSATION = "conversation"
    AGENT_TASK = "agent_task"
    STATUS_QUERY = "status_query"
    TASK_REFINEMENT = "task_refinement"
    CANCEL_TASK = "cancel_task"
    APPROVAL_DECISION = "approval_decision"


@dataclass(frozen=True)
class ConversationalIntent:
    turn_id: str
    raw_transcript: str
    normalized_transcript: str
    kind: IntentKind
    language: str = "pt-BR"
    confidence: float = 0.9
    target_project: Optional[str] = None
    requested_agent: Optional[str] = None
    requires_lateral_tool: bool = False
    created_at_ms: float = field(default_factory=lambda: time.time() * 1000.0)

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class ToolRequest:
    request_id: str
    turn_id: str
    tool_name: str
    params: Dict[str, Any]
    project_name: Optional[str] = None
    project_path: Optional[str] = None
    non_blocking: bool = True
    created_at_ms: float = field(default_factory=lambda: time.time() * 1000.0)

    @classmethod
    def create(
        cls,
        *,
        turn_id: str,
        tool_name: str,
        params: Optional[Dict[str, Any]] = None,
        project_name: Optional[str] = None,
        project_path: Optional[str] = None,
        non_blocking: bool = True,
    ) -> "ToolRequest":
        return cls(
            request_id=f"req-{uuid.uuid4().hex[:10]}",
            turn_id=turn_id,
            tool_name=tool_name,
            params=dict(params or {}),
            project_name=project_name,
            project_path=project_path,
            non_blocking=non_blocking,
        )


@dataclass(frozen=True)
class ToolProgress:
    request_id: str
    phase: str
    summary: str
    files_inspected: List[str] = field(default_factory=list)
    symbols_found: List[str] = field(default_factory=list)
    elapsed_ms: float = 0.0
    timestamp_ms: float = field(default_factory=lambda: time.time() * 1000.0)


@dataclass(frozen=True)
class PartialResult:
    request_id: str
    summary: str
    facts: List[str] = field(default_factory=list)
    files_inspected: List[str] = field(default_factory=list)
    symbols_found: List[str] = field(default_factory=list)
    timestamp_ms: float = field(default_factory=lambda: time.time() * 1000.0)


@dataclass(frozen=True)
class FinalResult:
    request_id: str
    tool_name: str
    ok: bool
    summary: str
    files_inspected: List[str] = field(default_factory=list)
    symbols_found: List[str] = field(default_factory=list)
    commands_executed: List[str] = field(default_factory=list)
    raw_payload: Dict[str, Any] = field(default_factory=dict)
    elapsed_ms: float = 0.0
    timestamp_ms: float = field(default_factory=lambda: time.time() * 1000.0)


@dataclass(frozen=True)
class ExecutionError:
    request_id: str
    code: str
    message: str
    recoverable: bool = True
    timestamp_ms: float = field(default_factory=lambda: time.time() * 1000.0)


@dataclass(frozen=True)
class Cancellation:
    request_id: str
    reason: str
    preserve_active_agent_work: bool = False
    timestamp_ms: float = field(default_factory=lambda: time.time() * 1000.0)


@dataclass(frozen=True)
class VoiceResolutionTruth:
    requested_voice: str
    configured_voice: str
    loaded_voice: str
    effective_voice: str
    effective_engine: str
    effective_language: str
    required_gender: str
    resolved_gender: str
    fallback_occurred: bool
    fallback_reason: Optional[str] = None
    status: str = "operational"

    def assert_strict_gender(self) -> None:
        if self.required_gender == "male" and self.resolved_gender == "female":
            raise RuntimeError(
                f"Blocked silent male->female fallback: requested={self.requested_voice}, "
                f"effective={self.effective_voice} ({self.resolved_gender})"
            )


@dataclass(frozen=True)
class TurnEvaluation:
    action: TurnAction
    reason: str
    intent: Optional[ConversationalIntent] = None
    recommended_hold_ms: int = 0
    acknowledgment_cue: Optional[str] = None
