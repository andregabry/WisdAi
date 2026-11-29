# Matriz de Licenciamento e Conformidade Comercial (`experiments/native-voice` & Pesquisa S2S)

Todas as tecnologias efetivamente embarcadas neste repositório experimental e na branch de produção mantêm 100% de compatibilidade comercial em licenças permissivas OSI (`MIT`, `Apache-2.0`, `BSD`), com **zero pacotes GPL/LGPL** em execução.

---

## 1. Matriz Completa por Componente Avaliado

| Tecnologia / Projeto | Licença Verificada | Uso Comercial Permitido? | Restrições / Cuidados | Estado no WisdAI |
| --- | --- | --- | --- | --- |
| **`open-jarvis/OpenJarvis`** (`8b07c88e`) | `Apache-2.0` | **Sim** | Manter atribuição (`NOTICE` / `LICENSE-OPENJARVIS.txt`). | **Adotado** no runtime gerenciado |
| **`Supertonic-3 ONNX` (`supertone`)** | `MIT` | **Sim** | Preservar copyright MIT. | **Ativo no app e no Lab (Tier 1)** |
| **`Kokoro-82M int8 ONNX`** | `Apache-2.0` | **Sim** | Atribuição Apache-2.0; executa via `sherpa-onnx` C-API sem puxar `phonemizer-fork` GPL. | **Ativo como alternativa masculina `pm_alex` / `bm_george`** |
| **`sherpa-onnx` C-API** | `Apache-2.0` | **Sim** | Zero pacotes Python GPL carregados. | **Ativo** |
| **`Faster-Whisper` + `CTranslate2`** | `MIT` | **Sim** | Atribuição MIT. | **Ativo** |
| **`llama.cpp` (`b12809` Metal) + `Qwen3-1.7B`** | `MIT` (`llama.cpp`) / `Apache-2.0` (`Qwen3`) | **Sim** | Atribuição Apache-2.0 / MIT. | **Ativo** |
| **`Qwen3-TTS` (`1.7B-VoiceDesign` / `0.6B`)** | `Apache-2.0` | **Sim** | Atribuição Apache-2.0; VoiceDesign cria voz original por texto sem clonar atores reais. | **Candidato Tier 2 recomendado (aguardando autorização de download)** |
| **`Chatterbox Multilingual`** | `MIT` | **Sim** | Deve usar áudio semente sintético ou próprio autorizado (nunca clonar vozes protegidas). | **Candidato Tier 2 secundário (aguardando autorização)** |
| **`Kyutai Moshi` / `moshi_mlx`** | `CC-BY-4.0` (pesos) / `Apache-2.0` (código) | **Sim** (com atribuição CC-BY) | Atribuição obrigatória; apenas EN no upstream atual. | **Pesquisa apenas** |
| **`NVIDIA PersonaPlex 7B`** | `NVIDIA Open Model License` (pesos) / `MIT` (código) | Condicional aos termos NVIDIA Open Model | Termos específicos NVIDIA p/ derivados comerciais e uso de voz; requer análise jurídica se adotado; só EN/CUDA hoje. | **Não adotado** |
| **`MiniCPM-o 4.5`** | `Apache-2.0` | **Sim** | Sem fala PT-BR oficial e RAM `>= 16 GB`. | **Não adotado** |
| **`Fish Speech` / `OpenAudio S1`** | Licença proprietária/pesquisa restritiva | **Não garantido / Restrito** | Restrições comerciais explícitas nos pesos recentes. | **Rejeitado** |
| **`piper-tts` / `phonemizer-fork`** | `GPL-3.0-or-later` | Copyleft forte (contamina distribuição proprietária se linkado) | Excluídos estritamente do `venv`. | **Banido do runtime** |
| **`huggingface.co/jgkawell/jarvis`** | Card `mit`, base `en-gb-x-rp` s/ dataset | **Risco elevado** | Sem dataset documentado + semelhança direta de personagem protegido + imprestável em PT-BR. | **Rejeitado** |
