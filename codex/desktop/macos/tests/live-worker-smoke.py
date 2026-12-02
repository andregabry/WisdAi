#!/usr/bin/env python3
"""Exercise the real local LFM3 worker with cached weights and no microphone."""
import base64
from array import array
import json
import os
import runpy
from pathlib import Path
import select
import subprocess
import sys
import time
import tempfile
import wave


def main():
    worker_path = Path(__file__).resolve().parents[1] / "WisdAILiveRuntime" / "live_server.py"
    sys.path.insert(0, str(worker_path.parent))
    worker_api = runpy.run_path(str(worker_path))
    eligible = worker_api["eligible_tools"]
    route = worker_api["direct_voice_intent"]
    validate = worker_api["final_spoken_reply"]
    assert route("qual projeto esta aberto", "", True)[1]["name"] == "query_active_project_status"
    assert route("que horas sao", "", False)[1]["name"] == "local_date_time"
    for command in ("preciso que voce faca uma validacao do que ja esta implementado",
                    "peca ao codex para analisar o projeto"):
        kind, tool = route(command, command, True)
        assert kind == "tool" and tool["name"] == "dispatch_agent_task"
        assert tool["arguments"]["instruction"] == command and "project_name" not in tool["arguments"]
        assert route(command, command, False)[0] == "reply"
    assert route("qual a previsao do tempo para amanha", "", False)[1]["arguments"]["tomorrow"]
    assert route("pesquise na web sobre vulcoes", "Pesquise na web sobre vulcões", False)[1]["arguments"]["query"] == "vulcões"
    assert route("calcule 142 dividido por 2", "Calcule 142 dividido por 2", False) == ("reply", "O resultado é 71.")
    assert "dispatch_agent_task" in eligible("da uma olhada no que ja construimos")
    assert "dispatch_agent_task" not in eligible("nao verifica se ainda falta alguma coisa")
    assert validate("<final>Brasília é a capital.</final>", "qual e a capital") == "Brasília é a capital."
    for leak in ("<think>Análise.</think><final>Olá.</final>", "<final>Devo responder em português.</final>",
                 "<final>A virtualização começa", "O usuário quer entender redes."):
        assert validate(leak, "como funciona") is None
    for rejection in ("nunca inicie uma tarefa no projeto", "nao analise o projeto",
                      "jamais interrompa a tarefa", "evite selecionar o projeto"):
        assert not eligible(rejection) & {"dispatch_agent_task", "cancel_task", "select_project"}
    assert "dispatch_agent_task" in eligible("pede ao codex para analisar o projeto sem alterar arquivos")
    env = {**os.environ, "HF_HUB_OFFLINE": "1"}
    with subprocess.Popen(
        [sys.argv[1], str(worker_path)],
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        bufsize=0,
    ) as worker:
        try:
            def receive():
                assert select.select([worker.stdout], [], [], 90)[0], "Worker response timed out"
                line = worker.stdout.readline()
                assert line, "Worker exited before replying"
                message = json.loads(line)
                assert message["op"] != "error", message
                return message

            def send(op, **fields):
                worker.stdin.write(json.dumps({"op": op, **fields}).encode() + b"\n")

            assert receive()["op"] == "ready"
            send("ping")
            device = receive()
            assert device["op"] == "pong", device

            send("load", engine="lfm3_mlx_q4")
            loaded = receive()
            assert loaded["op"] == "loaded", loaded

            send("cancel", turn_id="cancelled-fixture")
            assert receive()["op"] == "cancelled"
            send("cancel", turn_id="second-cancelled-fixture")
            assert receive()["op"] == "cancelled"
            send("process_text_turn", turn_id="cancelled-fixture", text="Bom dia.")
            cancelled = receive()
            assert cancelled["op"] == "turn_done" and cancelled["cancelled"], cancelled

            for index, (question, expected) in enumerate((
                ("Olá, tudo bem?", ("tudo bem",)),
                ("Como funciona a virtualização?", ("hardware", "sistema físico", "máquinas virtuais")),
                ("Qual é a capital do Brasil?", ("brasília",)),
                ("Quanto é dois mais três?", ("cinco", "5")),
            )):
                turn = f"semantic-{index}"
                send("process_text_turn", turn_id=turn, text=question,
                     system_prompt="Você é o JARVIS, assistente pessoal de propósito geral do WisdAI Live em português brasileiro.")
                reply = receive()
                assert reply["op"] == "assistant_text" and reply["turn_id"] == turn, reply
                assert any(term in reply["text"].casefold() for term in expected), reply
                assert receive()["op"] == "intent_complete"

            for turn in ("cold-request", "warm-request"):
                send(
                    "speak_clauses",
                    turn_id=turn,
                    clauses=["Bom dia. O sistema está pronto."],
                    language_name="Portuguese",
                )
                start = time.monotonic()
                chunks = 0
                while True:
                    message = receive()
                    assert message["turn_id"] == turn, message
                    if message["op"] == "turn_done":
                        break
                    assert message["op"] == "audio_chunk", message
                    samples = base64.b64decode(message["pcm_f32_b64"], validate=True)
                    assert samples and len(samples) % 4 == 0, message["op"]
                    chunks += 1
                assert chunks > 1 and not message["cancelled"], message
                print(
                    f"{turn}: {chunks} PCM chunks, first audio "
                    f"{message['first_audio_ms']:.1f} ms, total {(time.monotonic() - start)*1000:.1f} ms, "
                    f"peak Metal {message['peak_metal_mb']:.1f} MB",
                    flush=True,
                )

            if len(sys.argv) == 3:
                with tempfile.TemporaryDirectory() as directory:
                    source = Path(directory) / "question.aiff"
                    pcm_path = source.with_suffix(".wav")
                    subprocess.run(
                        ["/usr/bin/say", "-v", "Luciana", "-o", str(source), "JARVIS, você está me ouvindo?"],
                        check=True,
                    )
                    subprocess.run(
                        ["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(pcm_path)],
                        check=True,
                    )
                    with wave.open(str(pcm_path), "rb") as pcm:
                        assert (pcm.getnchannels(), pcm.getsampwidth(), pcm.getframerate()) == (1, 2, 16000)
                        samples = array("h", pcm.readframes(pcm.getnframes()))
                    audio = array("f", (sample / 32768 for sample in samples))

                turn = "ptbr-voice-question"
                send("process_audio_turn", turn_id=turn, sample_rate=16000, language_name="Portuguese",
                     pcm_f32_b64=base64.b64encode(audio.tobytes()).decode(),
                     system_prompt="Você é JARVIS, um assistente de voz. Responda brevemente em português brasileiro.")
                recognized = receive()
                assert recognized["op"] == "user_transcript" and "ouvindo" in recognized["text"].lower(), recognized
                reply = receive()
                assert reply["op"] == "assistant_text" and reply["text"] == "Sim, estou ouvindo. Pode falar.", reply
                assert receive()["op"] == "intent_complete"
                send("speak_clauses", turn_id=turn, clauses=[reply["text"]], language_name="Portuguese")
                output = array("h")
                while True:
                    message = receive()
                    assert message["turn_id"] == turn, message
                    if message["op"] == "turn_done":
                        break
                    assert message["op"] == "audio_chunk", message
                    data = array("f", base64.b64decode(message["pcm_f32_b64"], validate=True))
                    output.extend(int(max(-1, min(1, sample)) * 32767) for sample in data)
                assert output, "Empty spoken answer"
                with wave.open(sys.argv[2], "wb") as rendered:
                    rendered.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
                    rendered.writeframes(output.tobytes())
                print(f"PASS: {recognized['text']} → {reply['text']}", flush=True)
                send("process_text_turn", turn_id="project-status",
                     text="JARVIS, qual é o estado atual do desenvolvimento deste projeto?")
                routing = receive()
                assert routing["op"] == "tool_calls" and routing["calls"] == [
                    {"name": "query_active_project_status", "arguments": {}}
                ], routing
                assert receive()["op"] == "intent_complete"

            for index, question in enumerate(("Quanto é dois mais três?", "Que dia vem depois de terça-feira?")):
                send("process_text_turn", turn_id=f"conversation-{index}", text=question,
                     context_summary="O projeto ativo tem tarefas do Codex em andamento.")
                reply = receive()
                assert reply["op"] == "assistant_text", reply
                assert receive()["has_tools"] is False

            send("process_text_turn", turn_id="context-reference",
                 text="Qual foi o codinome que eu acabei de te dizer?",
                 context_summary="[Você]: O codinome desta conversa é Aurora.\n[Jarvis]: Vou lembrar de Aurora.",
                 system_prompt="Você é JARVIS. Converse em português brasileiro.", language_name="Portuguese")
            reference = receive()
            assert reference["op"] == "assistant_text" and "aurora" in reference["text"].lower(), reference
            assert receive()["has_tools"] is False

            # Cancel a real stream after receiving its first chunk and change chats.
            stale = {"session_id": "session-test", "conversation_id": "chat-one", "generation_id": "old-generation"}
            fresh = {"session_id": "session-test", "conversation_id": "chat-two", "generation_id": "new-generation"}
            send("speak_clauses", turn_id="interrupted", clauses=["Vamos revisar as tarefas do projeto."] * 8, **stale)
            first = receive()
            assert first["op"] == "audio_chunk" and first["generation_id"] == stale["generation_id"]
            send("cancel", turn_id="interrupted", **stale)
            send("speak_clauses", turn_id="replacement", clauses=["Podemos continuar."], **fresh)
            next_index = 0
            cancelled_old = False
            while True:
                event = receive()
                if event["turn_id"] == "interrupted":
                    assert all(event[key] == value for key, value in stale.items())
                    if event["op"] == "turn_done":
                        assert event["cancelled"]
                        cancelled_old = True
                    continue
                assert event["turn_id"] == "replacement"
                assert all(event[key] == value for key, value in fresh.items())
                assert cancelled_old
                if event["op"] == "turn_done":
                    assert next_index > 0 and not event["cancelled"]
                    break
                assert event["op"] == "audio_chunk" and event["chunk_index"] == next_index
                next_index += 1

            send("shutdown")
            assert receive()["op"] == "bye"
            assert worker.wait(timeout=10) == 0
            print(f"PASS: {device['device_name']}, model loaded in {loaded['load_ms']:.1f} ms")
        finally:
            if worker.poll() is None:
                worker.kill()


if __name__ == "__main__":
    main()
