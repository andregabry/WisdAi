"""Automated verification suite for experiments/native-voice."""

from __future__ import annotations

import asyncio
from pathlib import Path
import sys
import unittest

LAB_ROOT = Path(__file__).resolve().parent.parent
if str(LAB_ROOT) not in sys.path:
    sys.path.insert(0, str(LAB_ROOT))

from providers.base import MaleVoiceUnavailableError
from providers.mlx_audio_adapter import probe_nextgen_runtimes
from providers.sherpa_clean_tts import SherpaCleanTTSProvider
from runtime.contracts import DuplexState, IntentKind, ToolRequest, TurnAction
from runtime.duplex_coordinator import NativeDuplexCoordinator
from runtime.turn_manager import SemanticTurnManager, normalize_domain_terms


class NativeVoiceLabTests(unittest.TestCase):
    def test_strict_gender_blocks_female_fallback(self) -> None:
        tts = SherpaCleanTTSProvider()
        with self.assertRaises(MaleVoiceUnavailableError):
            tts.synthesize(
                "Teste",
                requested_voice="pf_dora",
                required_gender="male",
                language="pt-BR",
            )
        with self.assertRaises(MaleVoiceUnavailableError):
            tts.synthesize(
                "Teste",
                requested_voice="com.apple.voice.compact.pt-BR.Luciana",
                required_gender="male",
                language="pt-BR",
            )
        tts.shutdown()

    def test_semantic_turn_taking_and_normalization(self) -> None:
        self.assertIn("WisdMeet", normalize_domain_terms("analise whit meet"))
        self.assertIn("WisdAI", normalize_domain_terms("abra o wis day"))
        self.assertIn("Antigravity", normalize_domain_terms("use o anti gravity"))

        tm = SemanticTurnManager(active_project="WisdAI")
        hold = tm.evaluate(
            turn_id="t1",
            raw_transcript="Então...",
            is_assistant_speaking=False,
            has_active_lateral_task=False,
            silence_ms=600.0,
        )
        self.assertEqual(hold.action, TurnAction.HOLD_THINKING)

        bc = tm.evaluate(
            turn_id="t2",
            raw_transcript="uhum",
            is_assistant_speaking=True,
            has_active_lateral_task=True,
        )
        self.assertEqual(bc.action, TurnAction.BACKCHANNEL_IGNORE)

        barge = tm.evaluate(
            turn_id="t3",
            raw_transcript="Para um segundo, como está o andamento?",
            is_assistant_speaking=True,
            has_active_lateral_task=True,
        )
        self.assertEqual(barge.action, TurnAction.BARGE_IN)
        assert barge.intent is not None
        self.assertEqual(barge.intent.kind, IntentKind.STATUS_QUERY)

    def test_jarvis_ptbr_acoustic_baseline_and_duplex_lateral(self) -> None:
        async def _run() -> None:
            coord = NativeDuplexCoordinator(
                lab_root=LAB_ROOT,
                workspace_root=Path("/Users/andregabry/Project/WisdAI/codex/desktop/macos"),
                candidate_id="jarvis_baritone_m4",
                use_llama_server=False,
                enable_audio_hardware=False,
            )
            await coord.start()
            try:
                t1 = await coord.handle_user_utterance(
                    "Analise os arquivos de voz do WisdAI agora",
                    play_audio=False,
                    synthesize_reply=True,
                )
                self.assertEqual(t1.intent_kind, IntentKind.AGENT_TASK.value)
                self.assertTrue(t1.lateral_task_running or bool(coord.proactive_briefings))
                self.assertEqual(t1.audio_metrics["effective_voice"], "supertonic:m4")
                f0 = t1.audio_metrics["f0_hz"]
                self.assertIsNotNone(f0)
                self.assertGreaterEqual(f0, 75.0)
                self.assertLessEqual(f0, 165.0)

                # Foreground conversation remains responsive while lateral tool works
                await asyncio.sleep(0.05)
                t2 = await coord.handle_user_utterance(
                    "Como está o andamento dessa análise?",
                    play_audio=False,
                    synthesize_reply=True,
                )
                self.assertEqual(t2.intent_kind, IntentKind.STATUS_QUERY.value)
                self.assertNotIn("Hmm", t2.assistant_text)

                final = await coord.openjarvis.wait_active(timeout=10.0)
                self.assertIsNotNone(final)
                assert final is not None
                self.assertTrue(final.ok)
                self.assertGreater(len(final.files_inspected), 0)
                self.assertTrue(coord.proactive_briefings)

                # Nonexistent directory error handling (honest failure, no fabricated summary)
                bad = await coord.openjarvis.submit(
                    ToolRequest.create(
                        turn_id="t_bad",
                        tool_name="execute_agent_task",
                        project_path="/tmp/nonexistent-wisdai-repo-xyz-999",
                        non_blocking=False,
                    )
                )
                self.assertIsNone(bad)
                self.assertIsNotNone(coord.openjarvis.last_error)
                self.assertEqual(coord.openjarvis.last_error.code, "directory_not_found")
            finally:
                await coord.stop()
                self.assertEqual(coord.state, DuplexState.IDLE)

        asyncio.run(_run())

    def test_nextgen_runtime_probes_honest_without_downloads(self) -> None:
        probes = probe_nextgen_runtimes()
        self.assertIn("qwen3_tts_1_7b_voicedesign_mlx", probes)
        self.assertIn("kyutai_moshi_mlx_q4", probes)
        self.assertIn("nvidia_personaplex_7b", probes)
        self.assertTrue(probes["qwen3_tts_1_7b_voicedesign_mlx"].supports_pt_br)
        self.assertFalse(probes["nvidia_personaplex_7b"].supports_pt_br)

    def test_whisper_resamples_44k_and_transcribes_ptbr(self) -> None:
        from providers.whisper_stt import WhisperLocalSTTProvider

        stt = WhisperLocalSTTProvider()
        if not stt.is_available():
            self.skipTest("faster-whisper-base not cached locally")
        tts = SherpaCleanTTSProvider()
        try:
            res = tts.synthesize(
                "Auditoria concluida no projeto WisdMeet com Antigravity.",
                requested_voice="supertonic:m4",
                required_gender="male",
                language="pt-BR",
            )
            seg = stt.transcribe_wav_bytes(res.wav_bytes, language="pt")
            self.assertTrue(len(seg.text) >= 10, f"Expected non-empty PT-BR STT, got: {seg.text!r}")
        finally:
            tts.shutdown()


if __name__ == "__main__":
    unittest.main()
