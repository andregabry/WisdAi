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
