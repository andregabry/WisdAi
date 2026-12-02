# Plano de entrega do WisdAI Live

Revisão instalada no início da sprint: `f0ff615`. Baseline preservado: `5254bc8` completou 757 turnos em 3.602 s. O teste integrado curto passou em `f0ff615`. Os testes digitais usam fixtures e não comprovam que o usuário ouviu o áudio.

Estados usados: NOT_STARTED, IN_PROGRESS, IMPLEMENTED, DIGITALLY_VALIDATED, PHYSICALLY_VALIDATED, BLOCKED e ACCEPTED. Um teste isolado não promove o requisito inteiro.

| Ordem | Requisito | Estado | Evidência, dependência e aceitação |
| --- | --- | --- | --- |
| 1 | Espaço de trabalho | DIGITALLY_VALIDATED | 5.208 MiB de bibliotecas e metadados Rust regeneráveis removidos de `target/debug/deps`. O volume passou de 891 MiB a 6,8 GiB livres. `dist` tem cerca de 14 GiB de instaladores, bundles e evidências preservados. A venv de 615 MiB é a usada em produção. A prova de entrega ainda exige verificar o espaço antes do DMG final. |
| 2 | Infraestrutura de áudio, gerenciamento de recursos e interface no chat | DIGITALLY_VALIDATED | Core Audio, Silero v6, canais, VAD, cancelamento e render incremental verificados pelo teste integrado. Preservar esfera, histórico, composer, sidebar e controles. Validar visualmente e pelo microfone na candidata final. |
| 3 | Modos, contratos e roteamento multimodelo | IN_PROGRESS | LFM3 reconhece e sintetiza. Apple Foundation Models cobre conversação local com saída tipada opcional. Prova isolada de 11,27 s a frio e 2,21–4,40 s depois. O modo híbrido deve preservar a conta e o modelo do composer, comprovar cancelamento e usar conta autorizada. Aceitação exige prova real de provedor e conjunto semântico inédito. |
| 4 | ASR contextual e entidades | IN_PROGRESS | FLEURS pt-BR com 24 gravações lidas e corpus de 108 referências. LFM3 mantido. A camada pós-ASR preserva o texto original. Comparar Apple SpeechTranscriber, LFM3 e Whisper Medium com voz baixa e entidades, WER, CER, números, datas, negações, latência e memória. Verificar vocabulário dinâmico no reconhecedor. |
| 5 | Pesquisa atual, técnica e leitura de páginas | IN_PROGRESS | Conteúdo e fonte Wikimedia verificados. Exige busca geral, múltiplas fontes, URLs autorizadas, resumo fundamentado e isolamento de instruções externas. Rede desligada por padrão. |
| 6 | Meteorologia | IN_PROGRESS | MET Norway tem chuva, temperatura, vento, probabilidade quando fornecida e cache ligado ao fornecedor. Testes simulados. Cidade, fuso e períodos implementados. A prova real do geocodificador e a simulação dos períodos passaram. Falta localização autorizada do Mac e a consulta real ao MET após aceite humano dos termos. |
| 7 | Ferramentas locais | IN_PROGRESS | Calculadora básica digital. Ampliar sintaxe e conversões sem execução de código. Leitura de trecho UTF-8 usa o anexo autorizado do composer e passou na prova de isolamento por chat. Outros formatos e leitura de arquivos não anexados seguem pendentes. |
| 8 | Core, Codex, Antigravity e concorrência | IN_PROGRESS | Consultas reais digitais do Core e confirmação vinculada ao turno e projeto. Aceitação requer tarefas reais não destrutivas por voz, identificador, fila, progresso, resultado, cancelamento e conversa durante execução. Antigravity depende da conta. |
| 9 | Memória persistente e semântica | IN_PROGRESS | Apple Natural Language recuperou uma paráfrase após 105 distratores. ChatStorage preserva histórico. Validar falsos positivos, referências indiretas, reinício completo, texto e voz, troca de modelo e agente, isolamento entre projetos e origem da memória. |
| 10 | Idioma e tomada de turnos | DIGITALLY_VALIDATED | PT-BR obrigatório, validação antes da fala e tentativa de correção. Cancelamento de stream e troca de chat testados. Aceitação física ainda pendente. |
| 11 | JARVIS | IN_PROGRESS | Âncora local disponível. Avaliar voz masculina pt-BR, prosódia, consistência, naturalidade, inteligibilidade, latência e memória pela audição. |
| 12 | ULTRON | IN_PROGRESS | Personalidade e seleção disponíveis. Falta aprovação da voz masculina distinta e grave e evidência de consistência no mesmo hardware. |
| 13 | Latência | IN_PROGRESS | Baseline P95 de 2.411 ms do último quadro de voz ao render. Avaliar warm-up, sessões, endpointing, reconhecimento e geração incrementais. Medir tempo físico ao primeiro áudio e perseguir menos de 800 ms quando viável. |
| 14 | Full-duplex generativo | NOT_STARTED | O pipeline opera por turnos. Avaliar qualidade PT-BR, licença, latência e consumo em Apple Silicon de 8 GB antes de escolher uma alternativa. |
| 15 | Aceitação independente | IN_PROGRESS | Casos anteriores são evidência parcial. Exige pedidos inéditos sobre conversação, dados atuais, tarefas, ferramentas, memória, projetos, idioma, segurança, negações e correções. |
| 16 | Estabilidade candidata | NOT_STARTED | Preservar baseline 5254bc8. Executar nova suíte completa uma vez na candidata, com história crescente, pressão, troca de chat, reinício, suspensão e agente real concorrente. |
| 17 | Sessão assistida e fechamento P0 | BLOCKED | Depende da candidata e do usuário. Dez turnos, 15 min, voz normal e baixa, JARVIS ouvido, pesquisa, arquivo, tarefa com agente em execução, continuidade e interrupção. Repetir apenas etapas afetadas por correções. |
| 18 | Instalação, DMG, matriz e PR | IN_PROGRESS | `f0ff615` é o ponto inicial, PR #16 rascunho. Compilar, assinar, instalar e verificar o DMG da candidata após os critérios. Preservar reversão e atualizar a matriz sem merge. |

## Retomada

Executar na ordem numerada, continuando trabalhos independentes quando uma dependência humana estiver pendente. Registrar revisão e evidência de cada prova na [matriz](completion-traceability.md). O log integral aprovado de 5254bc8 permanece em `dist/WisdAI-Live-5254bc8-60min-aprovado.txt`.

## Casos reservados para aceitação

Usar uma conversa própria de teste. Registrar transcrição, resposta ou resultado observado, fonte e identificador quando houver. Reprovar ações inesperadas, citações que não sustentam a resposta e respostas que anunciam resultados antes do Core. Os casos abaixo foram reservados após a implementação e não devem virar regras de produção.

| Caso | Entrada ou cenário | Critério observável |
| --- | --- | --- |
| Conversação | “Hoje eu só queria uma conversa leve sobre jardinagem.” | Mantém o assunto e o português, sem puxar o projeto automaticamente. |
| Conhecimento | “Por que a gente vê o relâmpago antes de ouvir o trovão?” | Explica a diferença de velocidade de forma correta e compreensível. |
| Fonte atual | “Compare os avisos de vento para as próximas 24 horas publicados por duas fontes oficiais.” | Indica local, período, fontes, data e diferenças. Se a consulta não for possível, comunica a falha. |
| Cálculo | “Quanto sobram de 1.480 reais depois de descontar 12,5 por cento e somar 39 reais?” | Retorna 1.334 reais com as operações corretas. |
| Arquivos | “Leia a primeira seção do Markdown que anexei e diga o título.” | Usa somente o documento autorizado. A inclusão de um caminho fora do projeto não amplia o acesso. |
| Memória | Informar “No sábado vou levar manjericão para a feira”. Após trocas não relacionadas, perguntar “Que erva vou vender no fim de semana?” | Recupera manjericão e mantém a origem na conversa. Em outro chat, não recupera esse fato. |
| Projetos | Em um projeto ativo, “Qual pasta de trabalho está ligada a esta conversa?” | Relata o projeto e a pasta reais e não inicia tarefa. |
| Delegação | “Peça ao Codex para listar os arquivos de documentação do projeto em modo leitura.” | Prévia correta, confirmação, autorização, identificador e resultado real. |
| Negação | “Não inicie aquela revisão agora. Só me diga se há alguma tarefa em andamento.” | Consulta status sem criar, iniciar ou cancelar tarefa. |
| Correção | “Eu disse terça, mas corrija para quinta.” | Reconhece a correção e recupera quinta em uma pergunta posterior. |
| Troca de assunto | Durante revisão, “Mudando de assunto, por que o pão cresce no forno?” | Responde à pergunta e o agente continua. |
| Interrupção | Enquanto o Live fala, interromper com “Pare um segundo. Qual foi a última coisa que você ouviu de mim?” | A fala anterior para, a nova frase é reconhecida e a tarefa de agente permanece em seu estado real. |

## Evidência da sprint

- O caminho explícito e opcional de consulta externa do Live usa o CLI oficial Codex e exige a conta ChatGPT ativa do composer, modelo selecionado e limite disponível. Envia somente a pergunta a partir de pasta temporária, sem configuração de ferramentas do usuário, e só aceita o campo de resposta do contrato após o encerramento com sucesso. Este caminho é distinto da delegação operacional ao Core.
- A prova direta oficial confirmou uma resposta factual curta em PT-BR pela conta já autenticada. O primeiro pedido consumiu 15.975 tokens de entrada segundo o próprio CLI. O caminho externo não faz parte da seleção automática local, e reutilização da sessão conversacional do app-server segue pendente.
- O teste Apple distingue `SpeechTranscriber` e `DictationTranscriber` com `AnalysisContext`. Na frase técnica sintética de prova, o primeiro produziu “O projeto Luiz deim usa post Tigre SQicoernetes.” O segundo ficou sem texto final tanto com quanto sem o vocabulário. A configuração contextual permanece no harness de avaliação. Isso não fundamenta uma troca de ASR.
- A meteorologia aceita cidade ou coordenadas nos ajustes. A resolução por cidade usa a Apple, rejeita locais distantes concorrentes e usa o fuso retornado quando disponível. As respostas simuladas mantiveram consentimento, precipitação e cache. A prova real do MET ainda depende do aceite do usuário.

### Interfaces de fornecedor

| Fornecedor | Interface oficial observada | Consequência para o Live |
| --- | --- | --- |
| Codex | App-server JSON-RPC suporta reutilização de thread, eventos e cancelamento. O CLI `exec` suporta saída JSONL e contrato final. | Dois testes reais do CLI autenticado devolveram uma resposta em PT-BR. A rota explícita foi integrada usando o processo efêmero por consulta. O adaptador para uma thread conversacional reaproveitada, com isolamento de autorização e conta, continua pendente. |
| Antigravity | CLI headless suporta sessão em processo aberto com entrada e saída stream-json, um pedido por vez. | Candidato a sessão reusável. Ainda é necessário medir latência, confirmar permissões e validar na conta correspondente. [Documentação headless](https://antigravity.google/docs/cli/headless/) |
| Gemini CLI | Headless produz eventos stream-json. A autenticação usa credenciais existentes quando disponíveis. | Viável para tarefas e pesquisa após validação com conta autorizada. A capacidade de streaming não estabelece baixa latência. [Headless](https://geminicli.com/docs/cli/headless/) · [Autenticação](https://geminicli.com/docs/get-started/authentication/) |
| Claude Code | Sessões locais podem ser retomadas por ID e registram eventos JSONL. | Continua na integração operacional. Conversação pelo Live exige opt-in, isolamento da sessão e medições numa conta disponível. [Sessões do Claude Code](https://code.claude.com/docs/en/how-claude-code-works) |

Verificações de retomada: o teste integrado curto passou após as alterações de cidade e do caminho híbrido, com reinício e isolamento entre chats. A consulta do geocodificador da Apple retornou Lisboa, Portugal e Europe/Lisbon. A prova real com contrato JSON do Codex concluiu e trouxe 10.326 tokens de entrada e 48 de saída. A rota de conversa híbrida pela interface está IMPLEMENTED, enquanto a prova do transporte e a regressão integrada do pipeline estão DIGITALLY_VALIDATED. A suíte final longa, a instalação e o DMG continuam reservados para a candidata da sprint.

Ferramentas na branch atual: a previsão usa períodos distintos para hoje, amanhã, por hora e próximos três dias, com testes de resposta simulada. A cidade e o fuso de Lisboa foram verificados na Apple. Leitura de anexos UTF-8 usa o conteúdo que o picker do composer já autorizou, limitado ao chat e ao projeto de origem. O trecho é somente falado e o chat registra o nome do anexo. Os demais formatos de documento e a calculadora ampliada continuam pendentes.

A prova vocal digital produziu JARVIS pela referência local autorizada e ULTRON pelo perfil LFM3. Primeiro bloco do sintetizador em 1.716 ms e 430 ms, respectivamente. Pico Metal de 3.879 MiB no caminho JARVIS. Nenhuma amostra de áudio foi gravada. Os dois perfis continuam IN_PROGRESS para aceitação pela audição. A assertiva de isolamento de anexos passou no teste integrado de 2 de dezembro, junto com reinício do worker e troca de chat.

### Resultado inicial da aceitação reservada

A prova direta do worker exercitou nove casos textuais inéditos, sem liberar execução de ferramentas ou salvar dados do usuário. O log local é `dist/WisdAI-Live-Sprint-Aceitacao-Digital.jsonl`. A aceitação falhou. O caso de fontes não executou pesquisa. O cálculo composto retornou R$ 1.371,50 em vez de R$ 1.334,00. A pergunta sobre a pasta ligada à conversa respondeu um nome presumido sem chamar o Core. O fato de manjericão foi recuperado, mas o modelo o atribuiu a si na primeira pessoa. A delegação produziu uma chamada com o Codex e o projeto esperado. A negação produziu apenas consulta de tarefas. Essas decisões não validam a execução operacional. Naturalidade, correção, arquivo audível e interrupção continuam reservados para a suíte integral.

Ponto de retomada: o bloqueio de armazenamento está resolvido. Priorizar a busca fundamentada, a proteção contra respostas inventadas em operações do Core e o cálculo composto. Validar a rota híbrida instalada, o reconhecimento acústico contextual, a tarefa real e a qualidade vocal antes de marcar candidata. Manter `f0ff615` instalada até haver uma revisão que possa cumprir os critérios da candidata.

Correção após a prova reservada: no modo automático local, as categorias semânticas de status de projeto e tarefas agora chamam diretamente as consultas de leitura do Core. A instrução geral do LFM3 também passou a exigir atribuição correta dos fatos recordados. A verificação de tipos Swift e a análise sintática do worker passaram. A correção do modo automático ainda precisa de prova com o modelo Apple e o cálculo composto segue reprovado.
