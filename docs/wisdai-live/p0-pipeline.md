# Diagnóstico P0 da voz no aplicativo

A revisão de referência é `5cba6bc`, instalada em `/Applications/WisdAI.app`, versão 0.7.1, bundle `local.wisdai.desktop`. O bundle anterior `c5f2fcf` foi preservado. O motor selecionado para esta validação é LFM3-Audio-2B-MLX-4bit. O Python usa o virtualenv do perfil WisdAI e os hashes da revisão esperada foram verificados. O modelo opera por turnos com saída incremental.

## Correções

Em `live_server.py`, o resultado vazio de ASR encerrava o turno sem resposta. Agora retorna uma solicitação audível de repetição. O worker reserva stdout para NDJSON, serializa as escritas e envia mensagens informativas de bibliotecas para stderr. Essas falhas foram identificadas no código e em testes de protocolo. Ainda falta correlacionar a tentativa física relatada com uma etapa específica.

Em `WisdLiveCoordinator.swift` e `WisdLiveAudioEngine.swift`, o diagnóstico registra hora, sessão e resultado do início, Python, protocolo, autorização efetiva, inicialização do dispositivo, conversão PCM, detecção de fala, envio, ASR, resposta, PCM recebido, enfileiramento, render e encerramento. Não grava texto reconhecido, dados de áudio ou caminho do projeto. Render de Core Audio confirma entrega ao dispositivo. A confirmação acústica depende da escuta.

Nas configurações WisdAI Live, use Testar sessão de voz, Testar saída de áudio e Copiar relatório. Os demais estágios são exibidos conforme ocorrem na sessão. O botão de saída exercita o mesmo motor e buffer sem depender do reconhecimento.

## Verificações da revisão

- StateSmoke e RecoverySmoke passaram.
- O worker LFM3, com o Python local do app, reconheceu uma entrada digital PT-BR e produziu resposta incremental. Primeiro bloco de síntese em 175,7–180,5 ms e pico de 1668,1 MB Metal. São medições complementares que excluem dispositivos físicos.
- DMG, assinatura local e revisão instalada verificados. Sem alteração no layout integrado.
- A autorização efetiva e o resultado da conversação física exigem uma sessão da nova revisão. Dez turnos, barge-in, tarefa acionada verbalmente, 15 minutos de sessão, saída acústica e latência de ponta a ponta ainda aguardam validação.

## Evidência na instalação

Na sessão instrumentada do build `5cba6bc`, o worker chegou a pronto, o macOS confirmou autorização do microfone, o grafo VPIO iniciou, o app recebeu 55.680 amostras PCM convertidas de 48 kHz para 16 kHz e o LFM3 carregou com 1581 MiB ativos em Metal. A saudação foi enfileirada e chegou ao render do Core Audio 153 ms após o envio do pedido de síntese. A sessão encerrou. O log não registrou detecção de fala nem envio de um turno de usuário nessa sessão.

A revisão `b1871d7` reduz o limiar mínimo do VAD de 0,006 para 0,0015 RMS, reinicia a referência de ruído entre sessões e registra pico e limiar a cada quatro segundos. StateSmoke passou com um sinal de fala sintético mais baixo. Esses resultados localizam o ponto observado e testam a sensibilidade. A confirmação de reconhecimento de voz humana e resposta audível pela revisão nova permanece pendente.

## Auditoria de captura e VAD

A tentativa mais recente da revisão `b1871d7` ocorreu entre 20:46:39 e 20:46:58 UTC. O macOS concedeu acesso ao microfone e o VPIO iniciou a 48 kHz. O app contou 54.080 amostras convertidas, carregou LFM3 com 1582 MiB Metal e renderizou a saudação 146 ms após pedir a síntese. As três janelas de diagnóstico registraram RMS de pico `0.00000` com microfone desmutado. Não houve `vad.speech`, final de turno ou pedido de reconhecimento. A primeira falha observada está antes da classificação. O formato anterior arredondava valores pequenos, então o registro por si só não prova se o áudio era exatamente zero na entrada física ou onde o sinal foi perdido.

A revisão `dffe7b8` mede pico absoluto antes do conversor e pico RMS depois da conversão, preserva o limiar anterior, exige sinal no PCM para declarar escuta e tenta reabrir a entrada uma vez sem VPIO quando só recebe zero digital. Se continuar zero, distingue entrada nula de conversão nula. O VPIO mantém o processamento acústico do macOS quando a entrada funciona. No fallback permanece a proteção contra eco por nível durante a reprodução. A recuperação de mudança de rota descarta notificações do grafo anterior. O pre-roll guarda 160 ms sem persistência, e pausas internas passam junto do restante do turno. Turnos mais longos toleram uma pausa adicional de 160 ms. A saudação continua com captura simultânea. A interrupção preserva os quadros já acumulados.

Os diagnósticos incluem pico nativo, RMS convertido, piso de ruído, limiar, estado, amostras recebidas e descartadas, duração e motivo do endpoint, latência de envio até ASR e primeiro render. A probabilidade neural existe no laboratório. O app ainda não registra uma probabilidade Silero porque o modelo não participa do pipeline instalado.

### Silero no M2

O export streaming v6 de 1,25 MB, já presente no cache local, foi executado em ONNX Runtime ARM64 1.32.0 com uma thread de CPU. Dez casos de arquivo passaram. Voz atenuada, voz normal, atenuação com ruído, duas durações, pausa, fala misturada com ruído e turnos repetidos atingiram probabilidade de fala. Silêncio e ruído sintético ficaram abaixo de 0,05. A inferência em cada janela de 32 ms ficou em cerca de 0,08 ms P50 e 0,11 ms P95. Os casos de distância e interrupção são aproximações em arquivo, sem medir um microfone distante nem cancelamento acústico real.

O [teste reproduzível](../../codex/desktop/macos/tests/evaluate-silero.py) mantém o estado recorrente por caso. Como a falha observada surge antes de o VAD receber sinal utilizável, Silero é um candidato para a etapa seguinte de classificação e não foi colocado no caminho de produção desta correção. O LFM3, o Core, as contas e o histórico permanecem os mesmos.

- [Silero VAD](https://github.com/snakers4/silero-vad)

## Comparação física por caminho

O histórico do sistema ainda aponta a sessão de 20:46:39–20:46:58 UTC como a última tentativa observada. Não há evidência de sessão física nova no build dffe7b8. A origem do sinal zero não foi determinada.

Em Ajustes do WisdAI Live, o teste de microfone pode ficar aberto até ser encerrado. Compare a mesma frase, posição e dispositivo nos modos com processamento de voz, sem processamento de voz, tap direto e sessão completa. Os três primeiros modos não carregam LFM3. O tap direto usa um grafo de entrada sem conversão, reprodução ou envio ao runtime, mas ainda passa pelo AVAudioEngine. O log associa o ID padrão e o ID reportado pela unidade, os formatos e o estado da rota. Propriedades que o dispositivo não fornece aparecem como indisponíveis.

Os eventos registram apenas estatísticas numéricas da saída do tap, dos dois lados do conversor, da entrada do VAD e do lote enviado ao runtime. A saída do input node e a saída do Voice Processing I/O, quando ativo, chegam pelo mesmo tap. Não há observação independente da forma de onda anterior ao VPIO no mesmo grafo. Os logs de comparação devem determinar se o sinal se perde no caminho processado ou se já está ausente no caminho direto. O relatório pode ser copiado nas configurações, e os eventos técnicos permanecem no log unificado do macOS.

O P0 segue aberto. Causa raiz, comparação física, latência de ponta a ponta, consumo da revisão e os dez turnos audíveis continuam pendentes. A integração Silero depende da confirmação de sinal físico válido.

### Revisão instalada para a comparação

O bundle `e64fefa` foi verificado após a instalação em `/Applications/WisdAI.app`. A imagem `dist/WisdAI-Live-P0-Microfone.dmg` passou na verificação do hdiutil. StateSmoke, RecoverySmoke e uma verificação numérica do medidor passaram. Esta última distinguiu zeros digitais de valores de ordem 10⁻¹², contou NaN e infinito e verificou um buffer estéreo intercalado.

O inventário Core Audio do Mac apontou o microfone interno como entrada padrão, mono a 48 kHz. O dispositivo efetivo do AVAudioEngine será confirmado pelo evento `capture.device` da tentativa física.

## Correção da conversão multicanal e Silero no aplicativo

O laboratório nativo reproduziu o defeito sem o coordenador ou o LFM3. Com VPIO ativo, o tap de 48 kHz apresentou sete canais Float32 com pico de 0,092, enquanto a saída mono de 16 kHz teve pico exatamente zero em 79.993 amostras. O mesmo conversor com mapa explícito do canal 0 produziu pico de 0,101 com VPIO ativo. AUHAL, Audio Queue e o grafo sem VPIO também capturaram sinal físico não nulo na rota de 48 kHz. A primeira execução HAL usou uma rota padrão diferente de 24 kHz e retornou zeros, portanto não serve como comparação direta com a rota de 48 kHz.

O motor agora define explicitamente o mapa de canal na conversão mono do VPIO multicanal. A regressão Swift injeta uma forma de onda no canal 0 de um buffer discreto de sete canais e exige PCM convertido não nulo. Com o motor de produção e o mapa corrigido, o microfone detectou duas frases sintéticas em um teste acústico e o Core Audio renderizou 61.440 amostras de resposta. A confirmação auditiva e os dez turnos do usuário permanecem pendentes.

O Silero v6 usa Core ML em CPU, com janelas de 32 ms, contexto recorrente, histerese e os mecanismos existentes de pre-roll, endpoint e interrupção. A compilação verifica os SHA-256 do modelo MIT e empacota uma cópia local. O modelo Core ML vem da conversão FluidInference fixada em `b419383c55c110e2c9271fa6ee0ea83d03c70d96`. Os dez cenários digitais passaram. Se o Core ML falhar, o log identifica a recuperação para o VAD de energia.

- [Conversão Core ML fixada](https://huggingface.co/FluidInference/silero-vad-coreml/tree/b419383c55c110e2c9271fa6ee0ea83d03c70d96)

A repetição HAL na entrada padrão de 48 kHz confirmou 240.128 amostras, RMS 0,0147 e pico 0,0675. O teste com o motor corrigido, microfone e áudio sintético apresentou RMS após conversão de 0,0161 e pico 0,0732 em uma janela de fala. Um ensaio acústico separado chegou ao reconhecimento, mas a transcrição não correspondeu à frase sintética esperada. Esse ensaio não valida o reconhecimento de fala humana no ambiente.

O harness com entrada digital conhecida executou dois turnos em português no mesmo worker e recebeu respostas renderizadas no Core Audio. O reconhecimento levou 476–586 ms, o envio ao primeiro render levou 1,53–2,04 s e o pico Metal do LFM3 foi 1683,7 MiB. Os tempos excluem a fala física e a espera de endpoint. StateSmoke e RecoverySmoke também passaram. O harness é executado por `codex/desktop/macos/tests/run-live-digital-e2e.sh <python-do-runtime>`.

A revisão `0391377` foi instalada em Aplicativos. O pacote contém o Silero compilado e foi verificado por hdiutil e codesign. A conclusão requer a sessão física no aplicativo instalado, incluindo fala baixa, reprodução audível, continuidade de contexto, projeto ativo, tarefa não destrutiva, interrupção e encerramento.
