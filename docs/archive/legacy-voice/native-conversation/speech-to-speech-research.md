# Investigação de Arquiteturas Speech-to-Speech Nativas e Motores Expressivos

Análise técnica comparativa conduzida na Fase 2 avaliando modelos Speech-to-Speech (S2S) nativos end-to-end e arquiteturas expressivas de nova geração frente aos requisitos do WisdAI (PT-BR, voz masculina estilo JARVIS, full-duplex, execução local gratuita e tool calling em agentes de código).

> **Observação metodológica:** Nenhum modelo pesado externo listado abaixo (`PersonaPlex`, `Moshi`, `MiniCPM-o`, `Qwen3-TTS`, `Chatterbox`) foi baixado nem executado localmente neste Mac (`10 GiB` livre em SSD, `8 GB` RAM) para respeitar estritamente a regra contra downloads sem autorização do utilizador. Todas as especificações de modelos não presentes em `~/Library/Application Support/WisdAI/` refletem documentação oficial e verificações técnicas dos respectivos repositórios, claramente separadas do que foi testado localmente.

---

## 1. Modelos Speech-to-Speech End-to-End Investigados

### 1.1 NVIDIA PersonaPlex (`NVIDIA/personaplex`, `nvidia/personaplex-7b-v1`)
- **Arquitetura:** Modelo full-duplex de fala-para-fala (derivado do Moshi / codec neural Mimi) que escuta e gera áudio simultaneamente, permitindo condicionamento de persona via prompt textual e referência vocal.
- **Idiomas:** Documentação oficial cobre apenas **inglês**; não possui suporte oficial nativo para português brasileiro (`pt-BR`).
- **Requisitos de hardware:** ~`7B` parâmetros; requer ~`14–17 GB` VRAM em FP16 (ou ~`5–8 GB` VRAM com quantizações experimentais CUDA). Runtime oficial foca PyTorch/CUDA Linux; não possui pacote oficial nativo `MLX` otimizado para macOS `8 GB`.
- **Tool Calling:** Sem mecanismo nativo estruturado de `function_calling` para acionar ferramentas externas mantendo áudio duplex desacoplado sem arquitetura auxiliar.
- **Veredito para WisdAI:** **Inviável como motor principal local atual** (ausência de PT-BR + alvo CUDA / RAM incompatível com Apple M2 8 GB).

### 1.2 Kyutai Moshi (`kyutai-labs/moshi` / `moshi_mlx`, `kyutai/moshiko-mlx-q4`)
- **Arquitetura:** Rede temporal hierárquica (7B) com codificador/decodificador neural Mimi a `12,5 Hz` / `24 kHz`, operando verdadeiramente em **full-duplex contínuo** (`listen stream` + `speak stream` simultâneos com latência teórica ~`160–200 ms`), possuindo inclusive voz masculina oficial (`Moshiko`) em `MLX` quantizado `q4`.
- **Compatibilidade Apple Silicon (`moshi_mlx`):** Tem suporte oficial ao framework `MLX` no Apple Silicon (`moshiko-mlx-q4` pesa ~`4,81 GB` nos pesos / ~`5,19 GB` no repositório Hugging Face). Em Mac `8 GB` rodando macOS + WisdAI Swift UI + IDE/agentes + OpenJarvis, o conjunto estoura ou provoca swap severo; é praticável principalmente a partir de **`16 GB` RAM unificada** (e requer mais espaço livre em SSD que os `10 GiB` atuais).
- **Idiomas:** Modelos públicos oficiais Moshi (`Moshika` / `Moshiko`) foram treinados em **inglês**. Existe apenas o projeto separado `kyutai/hibiki` para tradução simultânea EN↔FR e pesquisa comunitária, mas **não há checkpoint oficial `moshi_mlx` fluente em PT-BR**.
- **Tool Calling:** O modelo gera texto interno paralelo ("inner monologue"), mas não executa `tool_use` agêntico nativo diretamente; exige um observador/orquestrador lateral.
- **Veredito para WisdAI:** **Melhor arquitetura S2S pura de referência para futuramente experimentar em inglês em Macs >= 16 GB**, porém **inadequada hoje como padrão para PT-BR em 8 GB**.

### 1.3 OpenBMB MiniCPM-o (`OpenBMB/MiniCPM-o`, `2.6` e `4.5` Omni-Flow)
- **Arquitetura:** Modelo multimodal (~`8B–9B`) integrando visão, compreensão de áudio e fala. A versão `4.5` introduziu modo **Omni-Flow full-duplex** capaz de observação e fala contínua.
- **Idiomas:** Compreensão textual abrange ~30+ idiomas, porém **a saída de fala duplex e voice cloning nativo documentados são restritos a inglês e chinês**. Não garante naturalidade nativa em `pt-BR`.
- **Apple Silicon:** Variantes comunitárias `MLX 4-bit` (ex.: `andrevp/MiniCPM-o-4_5-MLX-4bit`) recomendam **>= `16 GB` de memória unificada** e ocupam ~`6+ GB` em disco.
- **Veredito:** Descartado para 8 GB e insuficiente hoje para PT-BR conversacional nativo.

### 1.4 Qwen2.5-Omni / Qwen3-Omni
- **Arquitetura:** Paradigma Thinker-Talker capaz de ingerir áudio diretamente e produzir fala multilíngue, **incluindo português** oficial no ecossistema Qwen Omni.
- **Apple Silicon:** Modelos completos disponíveis no ecossistema `MLX` (ex.: `Qwen3-Omni-30B-A3B` 4-bit) exigem **>= `32 GB` a `64 GB` RAM**; versões menores completas (`7B`) ainda consomem > `8–12 GB` ativos em conjunto com LLM/agentes no sistema.
- **Veredito:** Promissor apenas para **Workstations `32 GB–64 GB+` (Tier Ultra)** ou nuvem autorizada no futuro; inviável no M2 `8 GB`.

### 1.5 Outros Modelos Pesquisados (`Freeze-Omni`, `LLaMA-Omni2`, `GLM-4-Voice`, `Ultravox`)
- **`Freeze-Omni` / `LLaMA-Omni2`:** Focados majoritariamente em inglês (com base Qwen2.5 `0.5B–7B` / Llama-3 `8B`); não possuem checkpoints oficiais `pt-BR` validados em `MLX` para Apple Silicon `8 GB`.
- **`GLM-4-Voice` (`9B`):** Bilíngue chinês/inglês (`THUDM/glm-4-voice-9b`), ~`18 GB` FP16 (~`6–8 GB` Q4 sem suporte `pt-BR` nativo).
- **`Ultravox` (`Fixie-ai`):** Excelente compreensor nativo Speech->Text/LLM (`8B–70B`), aceita português na entrada de áudio melhor que modelos EN-only, mas **não gera áudio diretamente** (continua dependendo de TTS externo) e modelos `8B` consomem > `5,5–6 GB` só para o LLM.

---

## 2. Arquiteturas Expressivas de Nova Geração (Síntese & Design Vocal)

### 2.1 Qwen3-TTS (`Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign` e `0.6B-CustomVoice`) — **Principal Candidato Tier 2**
- **Licença:** `Apache-2.0` (100% compatível com uso comercial).
- **Idiomas:** **Suporte oficial documentado para Português** entre os 10 idiomas nativos.
- **Diferencial decisivo para JARVIS:** O modelo `1.7B-VoiceDesign` aceita **descrição textual em linguagem natural** do timbre, idade, postura, cadência e emoção (ex.: *"barítono masculino calmo, maduro, dicção precisa e serena"*), criando uma voz original consistente sem clonar terceiros e sem DSP metálico artificial.
- **Requisitos via `mlx-audio`:**
  - `1.7B-VoiceDesign`: ~`3,8 GB` BF16 / ~`3,1 GB` MLX 8-bit / ~`2,1 GB` MLX 5-bit; exige cerca de `6–8+ GB` RAM quando somado a LLM local (recomendado **`16 GB` RAM** para rodar junto com `Qwen3-1.7B` + IDE, ou uso sob demanda em `8 GB` com risco de pressão de memória).
  - `0.6B-CustomVoice / Base`: menor (~`808 MB` 4-bit / ~`4 GB` RAM), porém **o VoiceDesign por prompt existe apenas no modelo `1.7B`**.

### 2.2 Chatterbox Multilingual (`resemble-ai/chatterbox` / `mlx-audio`)
- **Licença:** `MIT`.
- **Idiomas:** Suporte explícito multilíngue em **20+ idiomas incluindo Português (`pt-BR`/`pt-PT`)**.
- **Capacidade expressiva:** Zero-shot com ~5s de áudio de referência + controle contínuo de exagero emocional (`exaggeration`) e pausas naturais. Usa backbone Llama `0.5B`.

### 2.3 CosyVoice 2 / 3 (`FunAudioLLM`), Fish Speech / OpenAudio S1, Sesame CSM, Dia 1.6B
- **`CosyVoice 2/3` (`Apache-2.0`):** Alta naturalidade e streaming bidirecional, mas ecossistema primário PyTorch/CUDA/vLLM; suporte português menos maduro que Qwen3-TTS/Chatterbox em `MLX`.
- **`Fish Speech` / `OpenAudio S1`:** Suporta português e tags expressivas, **mas bloqueado por licença restritiva proprietária/pesquisa (Fish Audio License)** nos pesos recentes.
- **`Sesame CSM-1B` (`Apache-2.0`) & `Nari Dia-1.6B` (`Apache-2.0`):** Modelos nativamente em inglês upstream; requerem fine-tuning comunitário instável para PT-BR (`Dia1.6-pt_BR-v1`).

---

## 3. Conclusão Estratégica da Pesquisa

**Não existe hoje nenhum modelo Speech-to-Speech end-to-end em código aberto que combine simultaneamente:**
1. Execução confortável em **Apple Silicon `8 GB` RAM**,
2. **Fluência nativa em Português Brasileiro (`pt-BR`)**,
3. **Identidade masculina estilo JARVIS**,
4. **Licença comercial permissiva**, e
5. **Tool calling confiável integrado a agentes de engenharia.**

Portanto, a arquitetura tecnicamente vencedora para o WisdAI se divide em **dois níveis honestos de runtime**:
- **Tier 1 (Imediato, <= `8 GB` RAM — validado na Fase 3):** **Streaming Modular Full-Duplex Desacoplado Orientado a Eventos** (`VPIO Capture Contínua + TurnManager Semântico + FasterWhisper/SpeechAnalyzer -> Qwen3-1.7B Metal + Contratos Laterais Não Bloqueantes OpenJarvis -> Supertonic-3 44.1 kHz`). Resolve a artificialidade pela **dinâmica conversacional real** (nunca bloquear captura em ferramentas, nunca ler relatórios de chat literalmente, esperar hesitações humanas, responder status e refinamentos enquanto agentes trabalham em paralelo).
- **Tier 2 (`>= 16 GB` RAM — Mediante autorização de download de ~`2,1–3,1 GB`):** Substituir/complementar a camada de voz por **`Qwen3-TTS-12Hz-1.7B-VoiceDesign` (`MLX`, `Apache-2.0`)** ou **`Chatterbox Multilingual MLX` (`MIT`)** para salto expressivo de timbre JARVIS nativo em PT-BR; e em **`>= 24–32 GB`** opcionalmente experimentar S2S puro (`Moshi MLX` para EN / futuros checkpoints `Qwen-Omni` compactos para PT-BR).
