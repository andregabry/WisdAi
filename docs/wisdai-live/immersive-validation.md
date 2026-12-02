# Correção da experiência imersiva

## Diagnóstico

O banco SQLite do WisdAI continha uma mensagem com OpenJarvis e `127.0.0.1:64988`. A consulta foi somente leitura e não abriu o conteúdo de outras mensagens. O código ativo não referencia esse runtime e não havia processo ouvindo na porta. O worker efetivo é `live_server.py`, executado pelo Python MLX e conectado por stdio. O LFM3-Audio-2B INT4 vem da revisão `221ddc778422af5354d689b450f1a5e21d2b5616` em cache e não precisa de um servidor HTTP.

A regra anterior podia pausar por menos de 384 MiB estimados como disponíveis ou pelo cruzamento de uma estimativa de páginas com a quantidade de memória comprimida. Nenhum dos dois critérios prova alerta crítico do macOS. A captura desta rodada encontrou 8 GiB físicos, pressão 2 (moderada) e 35% no indicador `memory_pressure -Q`. O valor de memória Metal do worker é medido separadamente.

## Alterações verificáveis

- A ação existente apresenta a camada imersiva e inicia o motor automaticamente. X e Escape encerram apenas a voz. Configurações continuam na janela geral do app.
- O Canvas usa RMS real de captura e reprodução. O movimento ambiente representa a espera; estado e intensidade vêm do coordenador e do áudio. As cores distinguem JARVIS de ULTRON.
- Eventos críticos do macOS interrompem a sessão. A sondagem periódica exige duas medições críticas consecutivas. A recuperação automática tenta uma vez após três medições saudáveis. O estado de escuta só começa após confirmação do worker.
- Transcrições opcionais vão para o chat que estava ativo ao entrar. Chats temporários e sessões sem chat ativo não recebem gravações no histórico. Sem persistência, a sessão usa contexto recente em memória.
- A verificação de microfone foi testada com uma pergunta em português sintetizada no Mac. O LFM3 reconheceu a pergunta, mas inicialmente ecoou o texto como resposta. A correção responde com base no recebimento da fala e impede que um eco exato seja aceito como resposta conversacional.
- O estado do projeto vem do contexto Git observado e das tarefas do diretório ativo. A consulta não aciona um agente nem cria uma tarefa.

## Limites desta rodada

A prova digital de fala passa pelo reconhecimento, interpretação e emissão de PCM. Microfone físico, alto-falante, eco, interrupção acústica, sessão de quinze minutos com agentes e voz JARVIS aprovada exigem validação no app. O LFM3 permanece um pipeline por turnos com reprodução incremental. A entrada generativa duplex contínua e a avaliação de motores alternativos seguem em aberto.

## Resultados

- StateSmoke e RecoverySmoke aprovados com a consulta contextual e as condições de pressão críticas.
- O teste PT-BR offline reconheceu “Jarvis, você está me ouvindo?” e gerou “Sim, estou ouvindo. Pode falar.” O teste também confirmou o roteamento da consulta de projeto. Em duas requisições de síntese separadas, o primeiro áudio chegou em 173,0 e 167,9 ms no worker, com pico Metal de 1668,1 MB.
- RecoveryLive encaminhou uma tarefa descartável pela ponte real de voz. O Codex executou dois turnos na assinatura oficial, trocou de modelo após um limite injetado e passou os três testes preservando a implementação anterior.
- O app ARM64 foi compilado, assinado localmente, instalado em Aplicativos e iniciado. A automação de interface do macOS estava desativada. A abertura automática a partir do ícone e a reprodução acústica não foram testemunhadas por automação.
