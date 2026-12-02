#!/usr/bin/env python3
"""Evaluate the real local ASR on disjoint, synthetic PT-BR reference sets."""
from array import array
import base64
import importlib.util
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import wave

ROOT = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("endurance", ROOT / "live-endurance.py")
endurance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(endurance)

TEMPLATES = [
    "Hoje eu queria conversar sobre o projeto {project}, tudo bem?",
    "Não inicie nenhuma tarefa no projeto {project}.",
    "Nunca publique esse relatório do projeto {project}.",
    "Corrigindo: o projeto certo é {project}, e não o anterior.",
    "Qual foi a última decisão registrada no projeto {project}?",
    "A {person} explicou que o planejamento mudou para {date}.",
    "O orçamento ficou em {currency}, mas ainda falta validar o recibo.",
    "O identificador da tarefa é {number}, pode anotar?",
    "A revisão começa às {time} e termina logo depois do almoço.",
    "Me lembra de perguntar para {person} sobre o pull request.",
    "O build do projeto {project} falhou depois de atualizar a API.",
    "Primeiro confira o backend, depois faça uma pausa e me fale do frontend de {project}.",
    "Se o teste demorar, podemos conversar sobre outro assunto enquanto o agente analisa {project}.",
    "Quanto é {number} menos três? Responda em uma frase curta.",
    "A entrega não é em {date}; é na próxima semana.",
    "Oi, {person}!",
    "O deploy ficou pendente porque precisamos revisar o pipeline CI do projeto {project}.",
    "Quero trocar de assunto. Você consegue me dizer qual era o prazo original do projeto {project}, sem inventar?",
    "A {person} pediu uma análise somente de leitura, sem alterar arquivos nem enviar dados.",
    "A {person} disse que tem certeza, mas eu pedi que verificasse outra vez.",

    "Abra o relatório do projeto {project} e compare os resultados de hoje com os da última reunião.",
]
DEVELOPMENT = [
    ("Cedro", "Renata", "quarta-feira", "doze reais", "vinte e um", "dez horas"),
    ("Farol", "Maíra", "sábado", "noventa reais", "trezentos", "oito e meia"),
]
EVALUATION = [
    ("Aurora", "Bianca", "segunda-feira", "quatrocentos reais", "doze", "nove horas"),
    ("WisdAI", "João", "terça-feira", "quinze reais", "trinta e sete", "sete e meia"),
    ("Atlântico", "Luísa", "quinta-feira", "oitocentos e dois reais", "sessenta", "dez e quinze"),
    ("WisdMeet", "André", "sexta-feira", "cinquenta reais e vinte centavos", "oitenta e quatro", "duas da tarde"),
    ("Horizonte", "Gabriela", "domingo", "mil e vinte reais", "cento e onze", "seis horas"),
]


def corpus(rows):
    return list(dict.fromkeys(template.format(**dict(zip(
        ("project", "person", "date", "currency", "number", "time"), row)))
        for template in TEMPLATES for row in rows))


def fixture(text, voice, rate, variant, path, seed):
    source = path / "ref.aiff"
    output = path / "ref.wav"
    subprocess.run(["/usr/bin/say", "-v", voice, "-r", str(rate), "-o", str(source), text], check=True)
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                    str(source), str(output)], check=True)
    with wave.open(str(output), "rb") as audio:
        samples = array("h", audio.readframes(audio.getnframes()))
    gain = 0.15 if variant == "quiet" else 1.0
    noise = 0.008 if variant == "noise" else 0.0
    rng = random.Random(seed)
    pcm = array("f", (gain * value / 32768 + rng.uniform(-noise, noise) for value in samples))
    return base64.b64encode(pcm.tobytes()).decode()


def run(python, split, matched_quiet=False):
    development = corpus(DEVELOPMENT)
    evaluation = [text for text in corpus(EVALUATION) if text not in development]
    evaluation += ["O acesso é somente de leitura. Você entendeu?", "Não apague o ficheiro de configuração.",
                   "A revisão foi adiada para o dia vinte e dois de março."]
    assert len(evaluation) >= 100 and set(development).isdisjoint(evaluation)
    cases = development if split == "dev" else evaluation
    voices = ["Luciana", "Eddy (Português (Brasil))", "Flo (Português (Brasil))"]
    with tempfile.TemporaryDirectory(prefix="wisd-asr-") as tmp, subprocess.Popen(
            [python, str(ROOT.parent / "WisdAILiveRuntime/live_server.py")], text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE) as worker:
        def send(op, **fields):
            print(json.dumps(dict(op=op, **fields)), file=worker.stdin, flush=True)

        def receive(op):
            event = json.loads(worker.stdout.readline())
            assert event["op"] == op, event["op"]
            return event

        receive("ready")
        send("load")
        receive("loaded")
        for index, reference in enumerate(cases):
            variant = ("clean", "clean", "clean", "clean", "quiet", "noise")[(index // len(voices)) % 6]
            if matched_quiet and variant != "quiet":
                continue
            conditions = ("clean", "quiet") if matched_quiet else (variant,)
            for condition in conditions:
                pcm = fixture(reference, voices[index % 3], (155, 190, 225)[(index // 3) % 3],
                              condition, Path(tmp), index)
                for normalize_input in (False, True):
                    send("process_audio_turn", turn_id=str(index), sample_rate=16000, language_name="Portuguese",
                         pcm_f32_b64=pcm, transcribe_only=True, normalize_input=normalize_input)
                    result = receive("user_transcript")
                    waveforms = array("f")
                    waveforms.frombytes(base64.b64decode(pcm))
                    peak = max(map(abs, waveforms), default=0.0)
                    rms = math.sqrt(sum(x * x for x in waveforms) / max(1, len(waveforms)))
                    expected, actual = (endurance.normalized(text) for text in (reference, result["text"]))
                    negations = {"nao", "não", "nunca", "jamais", "nem"}
                    print(json.dumps(dict(split=split, normalize_input=normalize_input, variant=condition, voice=voices[index % 3],
                                          reference=reference, transcript=result["text"], ms=result["encode_ms"],
                                          rms=rms, peak=peak, clipped=sum(abs(x) >= 1 for x in waveforms),
                                          words=len(expected.split()), chars=len(expected),
                                          word_edits=endurance.edits(expected.split(), actual.split()),
                                          char_edits=endurance.edits(expected, actual),
                                          negation_loss=bool(set(expected.split()) & negations) and
                                          not bool(set(actual.split()) & negations)), ensure_ascii=False), flush=True)
        send("shutdown")
        receive("bye")
        assert worker.wait() == 0


if __name__ == "__main__":
    run(sys.argv[1], sys.argv[2], "--matched-quiet" in sys.argv[3:])
