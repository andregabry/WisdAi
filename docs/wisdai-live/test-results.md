# Resultados de testes

A auditoria anterior confirmou StateSmoke, RecoverySmoke, a compilação Swift otimizada, o ciclo offline de threads do binário instalado e a síntese offline no worker LFM3. Esses resultados são anteriores às correções desta rodada. Os smoke tests exercitam lógica e integração local. Eles não substituem microfone, reprodução, sessão conversacional prolongada ou tarefas autenticadas com provedores no app instalado.

## Verificações desta rodada

- StateSmoke e RecoverySmoke aprovados, incluindo preservação das preferências Live e migração legada idempotente.
- Ciclo de criação, leitura, renomeação, arquivamento, restauração e exclusão de threads passou no binário Codex instalado.
- Sintaxe Python, sintaxe JavaScript do Electron e sintaxe do script de empacotamento verificadas.
- Build Swift ARM64 otimizado, assinatura ad hoc e integridade do DMG verificadas. O app de validação foi instalado em paralelo em `dist/` e iniciou como processo macOS.
- Apple M2, 8 GiB. O teste local LFM3 passou com carga de 6358,3 ms, cancelamento prévio, síntese de dois pedidos, primeiro áudio de 185,9 e 162,4 ms e pico Metal de 1668,1 MB.
- Testes pendentes no app: microfone e saída, dispositivos, interrupção física, tarefa real durante conversa e sessão prolongada. A inspeção do Windows foi sintática.
- Após fixar a revisão do LFM3, os dois SHA-256 dos pesos passaram. Primeiro áudio de 178,9 e 163,9 ms, carga de 3996,5 ms e pico Metal de 1668,1 MB. A medição começa no pedido ao worker e exclui captura e reprodução físicas.
- RecoveryLive passou com dois turnos reais em assinatura ChatGPT oficial, limite injetado, troca de modelo na mesma conversa, três testes aprovados e remoção da conversa descartável. Antigravity, Claude, segunda conta OpenAI e concorrência entre provedores seguem pendentes.
