# WisdAI Live — rastreabilidade da implementação

| Requisito | Componente e implementação | Teste e evidência | Resultado e estado |
| --- | --- | --- | --- |
| Fluxo digital completo | WisdLiveAudioEngine, WisdLiveCoordinator, worker LFM3, Core Audio | `tests/run-live-coordinator-e2e.sh` injeta PCM na entrada usada pelo tap, passa pelo conversor de produção e pelo Silero. A reprodução é medida pelo render. | Não constitui medição acústica. |
| Histórico e recuperação | WisdLiveCoreBridge.buildSelectiveContextSummary e relevantPriorUserMessages, ChatStorage | StateSmoke testa recuperação após 10, 25, 50 e 100 turnos representados e troca de chat. O teste de integração semeia um facto uma vez no ChatStorage e exige o termo recuperado na resposta. | Parcialmente implementado. Recuperação literal no chat atual, no máximo 2.000 mensagens examinadas e três trechos acrescidos ao contexto recente. Parafraseamento sem vocabulário compartilhado e reinício completo do app ainda sem prova. |
| Precisão PT-BR | live_server.prepare_asr_pcm e reconhecimento LFM3 | 42 frases de desenvolvimento e 108 de avaliação, com três vozes sintéticas PT-BR, variações de velocidade, ruído e nível. | Parcialmente implementado. O ganho limitado melhorou o áudio baixo e as metas no conjunto limpo ainda não foram atingidas. |
| Comandos operacionais | WisdLiveCoordinator.requestVoiceIntent e executeToolCallsFromWorker, WisdLiveCoreBridge, autorização WisdAI Core | A transcrição é separada da decisão. Mutações aguardam confirmação explícita e o alvo resolvido é apresentado antes da execução. | Implementado, aguardando validação humana. Dispatch real via Codex e Antigravity, resultado e tarefa simultânea exigem sessão autorizada. |
| Latência | live_server.evaluate_intent_and_reply e WisdLiveCoordinator | Medição de ASR no mesmo corpus antes e depois. Telemetria de endpoint, contexto e render existente; resposta textual tem limite menor. | Parcialmente implementado. A síntese continua incremental após a decisão textual. Não há P95 acústico de 800 ms comprovado. |
| Isolamento | WisdLiveAudioEngine, WisdLiveCoordinator.handleWorkerMessage, fila Python | Identificadores obrigatórios, validação de PCM e sequência, cancelamento e época. A fila cheia devolve estado recuperável. | Implementado e validado nas regressões digitais de base. Troca de projeto durante síntese, reinício e interrupção acústica exigem validação adicional. |
| Memória e resistência | worker, Core ML, Core Audio e diagnósticos de pressão | Prova anterior de 628 turnos no runtime. A primeira tentativa da integração com dois LFM3 residentes sofreu pressão crítica real e recuperação. | Parcialmente implementado. A política libera cache entre operações; protege inferências ativas. Sessão de 15 minutos com agente real e prova de 60 minutos da aplicação continuam requisitos independentes do benchmark do worker. |
| JARVIS e ULTRON | WisdLivePersonality e TTS local | Ensaios anteriores em máquina de 8 GB confirmam síntese condicionada JARVIS e caminho sem a sua referência para ULTRON. | Implementado, aguardando avaliação auditiva. |
| Captura física e interrupção | VPIO, Silero, época da fila Core Audio e coordenador | Autoativação durante reprodução é uma hipótese para a sessão anterior. Limpeza de PCM e callbacks de render têm evidência técnica. | Implementado, aguardando validação humana de áudio completo e latência acústica. |
| Full-duplex generativo | LFM3 MLX e avaliação anterior de alternativas | A revisão opera por turnos, com captura simultânea e síntese incremental. PersonaPlex e Moshi não tiveram aprovação PT-BR/8 GB. | Não implementado no produto. |
| Interface | WisdLiveVoiceOrb e composer existente | Mantém controlos e estados reais de voz dentro do chat. | Implementado, aguardando validação humana nesta revisão. |

## Reconhecimento sintético pareado

Cada WAV de avaliação foi enviado ao mesmo LFM3 com e sem ganho. A normalização de comparação usa NFC, minúsculas, palavras Unicode e espaços únicos. A pontuação é ignorada. Números por extenso, dígitos e nomes são comparados literalmente. Por exemplo, «quinze» e «15» são contados como diferentes. WER e CER são calculados sobre a soma de edições de cada grupo e não são diretamente comparáveis com o ensaio anterior de cinco frases.

| Conjunto | N | WER original → ganho | CER original → ganho | Exatas original → ganho |
| --- | ---: | ---: | ---: | ---: |
| Avaliação total | 108 | 46,16% → 32,20% | 28,44% → 17,17% | 18 → 18 |
| Limpo | 72 | 30,66% → 30,66% | 14,83% → 14,83% | 16 → 16 |
| Voz atenuada | 18 | 101,79% → 26,34% | 76,19% → 16,26% | 1 → 1 |
| Ruído | 18 | 43,93% → 43,93% | 27,11% → 27,11% | 1 → 1 |

WER pode passar de 100% quando ocorrem muitas inserções. As perdas de negação na avaliação total passaram de dez para nove pela deteção de termos, o que não mede toda a semântica. A latência P50/P95/P99 do reconhecimento no worker passou de 519/761/805 ms para 520/722/779 ms na mesma metodologia. Não contém tempo acústico, Silero ou render.

No subconjunto pareado de 24 exemplos, Whisper Tiny MLX de 4 bits teve WER 172,82%, P95 de 319 ms e pico Metal de 256,3 MiB em execução isolada. O LFM3 com ganho teve WER de 33,01% e P95 de 547 ms nos mesmos exemplos. Tiny foi mais rápido, com precisão inferior. O macOS reportou que o reconhecedor nativo pt-BR não tinha suporte local disponível nesta máquina. O reconhecedor de produção permanece LFM3. [Implementação Whisper em MLX](https://github.com/ml-explore/mlx-examples/tree/main/whisper)

## Primeira execução de resistência da aplicação

O caminho digital completo, com render Core Audio e histórico real no ChatStorage de teste, passou no ensaio curto e nos marcos de dez e 25 turnos gerados. A prova longa inicial reprovou no marco de 50. As três perguntas anteriores com a palavra «codinome» podiam deixar o facto original fora da seleção por recência. A revisão de recuperação passou a excluir perguntas dos registos factuais antigos. O ensaio foi reexecutado com o mesmo critério de aprovação.

Na primeira execução, antes da correção de recuperação, 55 turnos medidos no coordenador produziram os seguintes valores. O início de «desde o último quadro de voz» é o quadro classificado pelo VAD na entrada digital, não um relógio acústico.

| Medida | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| Envio ao ASR | 334 ms | 492 ms | 824 ms |
| Envio ao render | 1.453 ms | 1.680 ms | 2.412 ms |
| Último quadro de voz ao render | 2.331 ms | 2.567 ms | 3.291 ms |
| Recuperação do contexto | 1,88 ms | 2,47 ms | 2,61 ms |

Amostras de recursos nessa execução mostraram Swift RSS de 34 a 50 MiB, Python RSS de 47 a 246 MiB, MLX ativo de 1.580,75 a 1.580,86 MiB e swap usado de 1.691 a 1.731 MiB. As contabilizações de RSS e Metal não são aditivas. Cinco ciclos offline de criação, leitura, arquivo, restauração e exclusão de chats do backend passaram em paralelo com o pipeline. O ensaio offline não executou inferência de agente externo.

## Resultado após corrigir a recuperação

A segunda execução aprovou recuperação nos marcos de 10, 25, 50 e 100 trocas, com 312 mensagens no último marco. Passou por 240 trocas e 1.335 segundos ativos antes da interrupção. O log do macOS registou fecho da tampa às 08:03:37 e suspensão de manutenção das 08:03:51 às 08:11:48. O timeout do aplicativo disparou às 08:11:48. Os watchdogs de arranque e resposta e o relógio do teste passaram a excluir tempo de suspensão. A execução subsequente deve comprovar a duração completa.

## Estado da entrega

As regressões StateSmoke, RecoverySmoke, Silero e worker passaram. As tentativas posteriores da suíte completa receberam PCM do worker na saudação, mas o Core Audio não reportou render. O teste de render independente do coordenador falhou também depois de o LFM3 concluir a síntese. O sistema reportava a tampa fechada. Isso confirma a falha na saída compartilhada e não determina sozinho a causa exata da ausência de render.

O binário de produção foi compilado e passou na verificação de assinatura local. A aplicação instalada permanece em `3f95c1e`. O instalador desta revisão aguarda a repetição do render e da resistência da aplicação. Para reproduzir a prova longa com a tampa aberta e sem suspensão por inatividade: `caffeinate -i env WISDAI_TEST_MINUTES=60 codex/desktop/macos/tests/run-live-coordinator-e2e.sh`.

## 1 de dezembro — saída recuperada e comparação local

Com a tampa aberta e os alto-falantes internos a 48 kHz, o teste de render independente completou dois turnos (620 e 862 ms do envio ao primeiro render). O teste do coordenador passou com recuperação após reinício do worker e troca de chat. A revisão `5e97701` foi instalada e teve a assinatura verificada.

Os modelos Whisper foram executados separadamente, offline, via MLX sobre as mesmas 108 formas de onda de referência. Os modelos Whisper receberam o PCM original. O LFM3 recebeu o ganho de produção depois da segmentação simulada. A coluna de latência mede somente o reconhecimento. As colunas de memória medem o processo isolado, sem adicionar RSS ao contador de Metal.

| Reconhecedor | WER total | WER limpo | WER atenuado | WER com ruído | CER total | Exatas | Negações perdidas | P50/P95/P99 ms | MLX ativo/pico MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| LFM3 com ganho | 32,20% | 30,66% | 26,34% | 43,93% | 17,17% | 18/108 | 9 | 520/722/779 | — |
| Whisper Base 8 bits | 61,19% | 71,93% | 37,95% | 46,73% | 30,40% | 8/108 | 15 | 107/150/437 | 99,6/472,3 |
| Whisper Small 4 bits | 44,84% | 23,93% | 28,57% | 137,38% | 23,52% | 15/108 | 8 | 277/321/403 | 194,6/982,4 |
| Whisper Medium 4 bits | 19,16% | 15,27% | 17,41% | 35,05% | 10,99% | 25/108 | 3 | 760/833/865 | 491,4/1.144,0 |

O alinhamento por palavra do LFM3 somou 266 substituições, 65 omissões e 59 inserções. No Medium foram 126, 65 e 41. Em verificações por presença de termos conhecidos, LFM3 e Medium preservaram respetivamente 50/115 e 59/115 entidades, 7/11 e 8/11 datas e 30/49 e 39/49 ocorrências numéricas. Esta contagem permite dígitos equivalentes, verifica presença literal e não mede papéis semânticos. A vantagem do Medium em precisão ainda inclui latência e memória adicionais. Nenhum modelo Whisper foi instalado no WisdAI.

O SpeechTranscriber do macOS 27.0.1 reportou português brasileiro instalado localmente e transcreveu a frase de prova. O reconhecedor legado SFSpeechRecognizer não tinha suporte local pt-BR na verificação anterior. whisper.cpp não estava instalado. A implementação oficial oferece Metal e Core ML no Apple Silicon e modelos multilíngues, com licença MIT. [Apple SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber) · [whisper.cpp](https://github.com/ggml-org/whisper.cpp) · [OpenAI Whisper](https://github.com/openai/whisper)

### Resistência de dezembro e correção do teste

A repetição com a tampa aberta completou o trabalho do laço de 60 minutos. Os logs unificados confirmam 710 reconhecimentos e renders, incluindo os controlos iniciais e as perguntas de contexto nos marcos 10, 25, 50 e 100. O processo de teste saiu com erro numa asserção posterior ao laço: a verificação procurava o evento único de inicialização do Silero no buffer circular dos últimos 200 eventos. A asserção foi movida para depois dos turnos iniciais. A saída da suíte em si não foi verde. A prova de áudio físico continua separada.

| Métrica digital do coordenador | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| Envio ao reconhecimento | 330 ms | 384 ms | 638 ms |
| Envio ao primeiro render | 1.419 ms | 1.520 ms | 1.813 ms |
| Último quadro de voz ao primeiro render | 2.297 ms | 2.411 ms | 2.669 ms |
| Preparação do contexto | 4,54 ms | 7,14 ms | 7,85 ms |

O MLX ativo ficou entre 1.580,75 e 1.580,86 MiB. O pico Metal foi 2.057,98 MiB. Nas 2.842 amostras, o RSS Swift variou entre 25 e 52 MiB, o RSS Python de 21 a 198 MiB e o swap usado de 1.766 a 2.362 MiB. Houve 62 amostras de pressão moderada e nenhuma pausa por pressão crítica. O histórico é SQLite em memória no teste. Uma nova reativação com o Mac aberto recuperou a saída após a suspensão anterior. A transição de suspensão e recuperação dentro da mesma sessão ainda exige prova.

### Decisão de arquitetura

| Candidato | WER nas 108 referências | WER nas 24 gravações humanas | CER nas 24 gravações | Exatas nas 24 | ASR humano P50/P95/P99 |
| --- | ---: | ---: | ---: | ---: | --- |
| LFM3 com ganho | 32,20% | 4,78% | 1,71% | 11 | 1.113/1.629/2.095 ms |
| Whisper Medium 4 bits | 19,16% | 4,78% | 2,01% | 10 | 906/1.103/1.187 ms |
| Apple SpeechTranscriber | 23,78% | 8,12% | 4,24% | 8 | 225/310/339 ms |

A amostra humana inclui 24 gravações distintas da partição de teste pt-BR do Google FLEURS, CC BY 4.0, revisão `c176a772dc5e1ced954fdd22af1a3bf5be2cbe6e`. As gravações locais não foram incluídas no repositório. Trata-se de fala lida. Os resultados não se estendem automaticamente à conversa espontânea, a nomes de projetos ou a voz baixa no microfone. O Apple teve P95 de 139 ms nas referências sintéticas, mas perdeu dez negações contra nove do LFM3. Sua memória interna do serviço macOS não foi atribuída ao processo Swift de teste.

Nas mesmas 18 frases, com voz, velocidade, texto e origem fixos, o LFM3 teve WER de 25,89% em nível normal e 26,34% em nível atenuado após ganho. Antes do ganho, a versão atenuada teve 101,79%. Nenhuma amostra do ensaio pareado clipou. Isso separa o efeito de nível da composição diferente dos grupos originais. A transcrição de ficheiros contorna o Silero e não mede cortes acústicos reais.

Mantém-se a arquitetura A como padrão em 8 GB. O Medium melhora a amostra sintética e reduz a latência na amostra humana longa, com mais de 1.100 MiB de pico Metal isolado. Empatou em WER humano e teve menos referências exatas. Não há demonstração de vantagem operacional sustentada enquanto o LFM3 permanece residente e agentes estão ativos. O Apple reduz a latência com perda de exatidão na amostra humana. A meta de WER limpo foi observada apenas na pequena amostra humana lida, e as metas de frases exatas, vocabulário de projeto e conversa real continuam em aberto. [Google FLEURS pt-BR](https://huggingface.co/datasets/google/fleurs/tree/c176a772dc5e1ced954fdd22af1a3bf5be2cbe6e/data/pt_br)

### Revisão instalada e aceitação física

A revisão `5e97701` foi instalada depois das provas independentes e integradas de render. Em 1 de dezembro, o DMG `WisdAI-Live-Validacao-PTBR.dmg` instalou a revisão assinada `1cfefea742608e586f59eb1611bf2abb2064630a` em `/Applications/WisdAI.app`. A assinatura e a revisão do bundle instalado foram verificadas. O teste direcionado de dois minutos após a correção da asserção, com reinicialização do worker, registrou `session.closed result=ok`.

O P0 aguarda a sessão física conjunta de pelo menos 15 minutos. Os critérios incluem dez turnos em português brasileiro, voz normal e baixa, interrupção, continuidade entre texto e voz e uma tarefa de leitura no projeto ativo enquanto a conversa prossegue. A naturalidade conversacional, as identidades JARVIS e ULTRON e o full-duplex generativo seguem pendentes da estabilização. O PR #16 permanece como rascunho.

### Inteligência conversacional

A captura usa AVAudioEngine, cancelamento de eco do sistema e Silero Core ML. O LFM3 MLX continua responsável por transcrição, geração geral, seleção das ferramentas elegíveis e síntese. Os resultados de reconhecimento humano e sintético da seção anterior continuam sendo a base da seleção de ASR. O reconhecedor atual não tem um contrato de vocabulário contextual. A menção isolada e ambígua a WisdAI tem uma resposta de esclarecimento, sem correção global da transcrição.

Antes da alteração, o prompt privilegiava engenharia, limitava todas as respostas a duas frases e o worker retirava tags de qualquer saída antes de publicá-la. Agora o roteamento resolve saudações, data e hora, consultas explícitas ao projeto e pedidos definidos de validação e delegação. A geração geral requer um elemento final completo, realiza uma segunda tentativa em formato inválido e aplica identificação de idioma no coordenador antes de exibir ou falar. Projetos inequívocos vêm do ProjectContextResolver. O contexto recente e a recuperação seletiva usam ChatStorage e a conversa ativa. O prompt usa o nome do projeto sem passar seu diretório ou os identificadores de conta.

O Core recebe a instrução original após confirmação e continua responsável pela conta, modelo, política do diretório, permissões e fila. O Codex usa app-server. As integrações CLI dos demais agentes permanecem no fluxo assíncrono existente. O ExecutionEventBus distingue início, espera, conclusão e falha. A prova de decisão cobre o pedido ao Codex sem executar uma tarefa real. Consultas ao relógio do Mac funcionam localmente. Meteorologia e pesquisa geral aguardam uma integração autorizada de fontes atuais. A oferta gratuita do Open-Meteo tem restrição de uso não comercial. A sessão acústica com agente ativo, o reconhecimento contextual especializado, os controles de modo híbrido e a evolução vocal seguem pendentes.

A prova semântica no Apple M2 verificou saudação, virtualização, Brasília como capital e dois mais três, seguida de recuperação de contexto e cancelamento de áudio em geração. Na prova fria e quente de síntese, os primeiros blocos chegaram em 229 e 168 ms, com pico Metal de 1.771 MiB. A frase sintética sobre escuta passou pelo reconhecimento e gerou áudio em português. O teste integrado isolado verificou Silero, conversor, LFM3, Core Audio, recuperação após reinício do worker e isolamento de chat. A execução paralela dos testes de modelo foi interrompida pela proteção de recursos do macOS, que permaneceu ativa.

A revisão de produção `0dded8349a183ddbeb60d6b4bbbf0c1a66e9c771` foi compilada, assinada localmente e instalada em `/Applications/WisdAI.app`, com verificação recursiva da assinatura. A atualização reutilizou os binários auxiliares assinados da instalação anterior. O empacotamento em DMG falhou ao assinar uma cópia do binário auxiliar com menos de 1 GiB de espaço livre. Os logs da revisão anterior registraram quatro reconhecimentos e cinco renders na sessão física. A passagem por todo o fluxo e o conteúdo audível na revisão atual ainda aguardam a prova com o usuário.

### Fontes públicas, entidades e recuperação

| Requisito | Fluxo | Teste e limite |
| --- | --- | --- |
| Rede autorizada | `WisdLivePublicSources.lookup` e ajustes gerais do Live | Pesquisa explícita envia somente a consulta para a Wikimedia. A ferramenta devolve o título e o link de um artigo em português, sem cobertura geral da web ou leitura de páginas arbitrárias. |
| Previsão | `weather_forecast` → `WisdLivePublicSources.lookup` | Coordenadas configuradas manualmente, consentimento separado para os termos do MET Norway e cache local. Mostra o intervalo arredondado de temperatura no fuso do Mac, com atribuição. O uso real fica condicionado à aceitação dos termos. |
| Cálculos | `direct_voice_intent` | Teste de divisão e rotas locais para quatro operações com dois inteiros. |
| Entidades | `fuzzyMatchProject` e catálogo limitado enviado somente ao worker local | Empates e correspondências ambíguas pedem esclarecimento. Isso atua após a transcrição e não constitui vocabulário dinâmico no reconhecedor. |
| Memória | `relevantPriorUserMessages` | Teste de recuperação de um codinome por “apelido”. Equivalências limitadas ao índice de consulta, com histórico e transcrição originais preservados. |
| Idioma e latência | `handleWorkerMessage` e `evaluate_intent_and_reply` | Respostas curtas em inglês conhecidas e respostas identificadas com alta confiança em outro idioma são rejeitadas. Eventos incluem tempos de decisão, geração, validação e contagem de tentativas. Isso não comprova sotaque do sintetizador. |

A integração meteorológica adapta dados do MET Norway em uma faixa de temperaturas arredondada. [Licença CC BY 4.0 e atribuição](https://docs.api.met.no/doc/License.html) · [Termos do MET Weather API](https://docs.api.met.no/doc/TermsOfService.html) · [Regras da API Wikimedia](https://www.mediawiki.org/wiki/Wikimedia_APIs/Access_policy)

O modo de conversação permanece local. O lançamento assíncrono de agentes pelo Core continua separado da produção de respostas. Ainda faltam um modo híbrido conversacional comprovado, leitura de páginas e arquivos por ferramenta geral, prova acústica de ASR comparativa, reativação após suspensão, aprovação das duas vozes e execução real assistida. O pipeline continua operando por turnos.

A revisão `5254bc8f89d8e5b056144a3883067e8e8d384d15` foi instalada a partir do DMG verificado `WisdAI-Live-Fontes-Contexto.dmg` e passou na verificação recursiva de assinatura em Aplicativos. Havia 3,7 GiB livres antes do empacotamento. A consulta real de teste à Wikipédia retornou o artigo Virtualização. Uma prova Swift com respostas HTTP simuladas verificou rede desativada, consentimento do MET, dados de previsão, cache e fonte Wikimedia. A suíte de 60 minutos foi iniciada com a asserção corrigida e registrou sucesso inicial no reinício do worker, na troca de chat e na recuperação durável. O resultado final e a sessão física seguem em aberto.

### Revisão de 2 de dezembro

A execução longa de `5254bc8` terminou aprovada após 3.602,29 segundos e 757 turnos do laço, além dos turnos de controle e dos checkpoints de recuperação. O log integral local foi preservado em `dist/WisdAI-Live-5254bc8-60min-aprovado.txt`. Embora a suíte tenha usado o caminho de processamento e renderização Core Audio, o dispositivo físico, um agente real concorrente e a reativação após suspensão não foram validados por ela.

| Requisito | Fluxo | Evidência e alcance |
| --- | --- | --- |
| Conversação multimodelo local | `WisdLiveCoordinator.requestVoiceIntent`, `WisdLiveLocalDecision` | Opção habilitada pelo usuário. O modelo Apple gera um resultado tipado e pode responder a conversas e perguntas gerais. O LFM3 permanece em ASR, TTS e tratamento dos pedidos operacionais. A prova avulsa confirmou suporte pt-BR. Mediu 11,27 s a frio e 2,21–4,40 s nas amostras seguintes. A pergunta factual caiu na classe de conversa, que usa a mesma rota. Um texto que alegava delegação foi produzido na estrutura e seria descartado antes de falar, pois a categoria operacional segue ao Core. |
| Memória | `WisdLiveCoreBridge.relevantPriorUserMessages` | Vetores de sentença de 640 dimensões no sistema e recuperação lexical complementar. Uma paráfrase sem interseção lexical recuperou o fato após 105 mensagens distratoras. Janela semântica de 128 fatos, cache em memória e filtragem prévia pelo chat atual. Não há índice persistente. |
| Entidades | `projectCandidates(in:)` | Pesquisa em todos os nomes cadastrados e passa ao worker apenas candidatos mencionados, com limite no contexto de saída. Preserva a transcrição. O ASR continua sem injeção de vocabulário dinâmico. |
| Correção de idioma | `deliverGeneratedAnswer` e `force_local_reply` | Uma tentativa adicional no LFM3, sem ferramentas, quando o detector identifica resposta em outro idioma. A pronúncia brasileira ainda precisa de validação acústica. |
| Leitura com fonte | `WisdLivePublicSources.lookup` | Busca a introdução textual do artigo da Wikipédia e seleciona até duas frases, com o link publicado no chat. Validação real do endpoint com Virtualização. Escopo limitado à Wikipédia e à introdução. [MediaWiki](https://www.mediawiki.org/wiki/API:REST_API) |
| Previsão | `WisdLivePublicSources.lookup` | Usa precipitação e probabilidade horárias quando presentes, além de vento e temperatura, e usa a expiração do fornecedor para a cache. Dados reais do MET ainda dependem do aceite. |

A revisão de produção `f0ff615ee546cd2c62806b8b25934a7268e21591` foi compilada, assinada e instalada em `/Applications/WisdAI.app`, com assinatura verificada recursivamente. O teste integrado curto passou com reinício do worker e troca de chat. A prova de produção da busca retornou conteúdo real da Wikipédia e o link. A prova simulada da previsão cobriu chuva, probabilidade, vento, expiração e cache. O volume tinha cerca de 398 MiB livres ao concluir a instalação, abaixo do espaço de trabalho esperado para empacotar o bundle de aproximadamente 650 MiB. O DMG desta revisão e a sessão física seguem pendentes.

### Sprint de conclusão

O [plano persistente](final-delivery-plan.md) registra os critérios, bloqueios, casos inéditos e a ordem de retomada. A limpeza de 5.208 MiB de cache Rust regenerável recuperou espaço sem remover bundles, modelos ou a venv de produção. O baseline longo permanece em `5254bc8`.

A consulta híbrida explícita usa o Codex oficial, com a conta ChatGPT ativa e o modelo do composer, mediante ajuste de privacidade. O processo recebe somente a pergunta, usa diretório temporário e contrato de resposta final. Duas consultas públicas reais pelo CLI terminaram com sucesso. A consulta com contrato estruturado retornou a explicação do arco-íris com 10.326 tokens de entrada e 48 de saída. A rota ainda precisa de exercício através da interface instalada e de validação de cancelamento remoto. O modo automático local continua separado.

O ensaio do Apple DictationTranscriber com `AnalysisContext` não retornou transcrição final na amostra técnica. O SpeechTranscriber retornou texto, mas perdeu os três nomes testados. A opção contextual permanece na suíte comparativa. A previsão aceita cidade e fuso retornado pela Apple nos ajustes. A consulta real ao MET continua condicionada ao aceite dos termos.

Os ajustes meteorológicos aceitam cidade. A chamada real à Apple resolveu Lisboa, Portugal, para o fuso Europe/Lisbon. Respostas do MET simuladas verificaram previsão horária e de vários dias, condições, temperatura, precipitação, vento e cache. A sessão com o MET real continua pendente. `readAttachedText(named:)` lê só o trecho inicial UTF-8 de anexos selecionados no composer e vinculados ao mesmo chat e projeto, sem receber um caminho do modelo nem enviar o conteúdo ao Codex. O histórico registra a identidade do anexo, sem repetir o trecho lido.

O ensaio vocal local usou a referência autorizada sem salvar áudio. JARVIS com Qwen3 apresentou primeiro bloco em 1.716 ms, duração de 3,04 s e pico Metal de 3.879 MiB. Em seguida ULTRON, no LFM3, apresentou primeiro bloco em 430 ms e duração de 3,36 s. O pico retornado em ULTRON era cumulativo do mesmo processo e não mede a memória individual. Não houve amostras em escala plena em nenhum dos dois casos. A identidade escolhida no modo de clonagem agora recusa a síntese se faltar uma referência válida. Naturalidade, timbre e aprovação de ambas as vozes dependem de audição.

A prova reservada em texto reprovou a aceitação da branch por ausência de pesquisa no cenário atual, resultado incorreto no cálculo composto e resposta de projeto sem consulta ao Core. A delegação e a negação foram encaminhadas como esperado; as chamadas resultantes não foram executadas. O plano persistente aponta os próximos reparos e identifica a evidência local.
