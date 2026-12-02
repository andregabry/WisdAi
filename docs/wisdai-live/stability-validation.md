# WisdAI Live — estabilidade e isolamento

A sessão física em `5d22f53` parou por pressão crítica reportada pelo macOS, com temperatura nominal. O diagnóstico mostrou pico Metal de 2.212 MiB, aproximadamente 0,63 GB disponíveis para uso importante no volume e, na amostragem subsequente, 3.634 MiB de swap ocupados. A contribuição de outros processos para o evento histórico não pode ser reconstruída. Uma repetição digital de 12 turnos na versão anterior manteve o MLX ativo em 1.580,86 MiB após aquecer e o cache estabilizou em aproximadamente 263 MiB. A pressão daquele evento foi real. As medições disponíveis não demonstram fuga do LFM3.

A correção limita a fila a três pedidos pendentes e descarta pedidos cancelados antes de descodificar PCM. Num M2 de 8 GiB, o limite normal de cache é 256 MiB. Em pressão moderada passa a 64 MiB e o worker liberta o cache num limite seguro entre operações. A proteção crítica continua ativa. A versão anterior misturava leitura de PCM antigo e atribuição do primeiro render ao turno novo. Agora a fila de áudio invalida a época anterior ao cancelar. A sessão, conversa, turno e geração são verificados antes de aceitar eventos, e a síntese só aceita blocos consecutivos da geração em curso. O histórico persistente não é removido por essa política.

## Resistência com o modelo real

Execução contínua no M2 de 8 GiB com referências sintéticas em PT-BR, ASR, geração de texto e síntese de PCM. O teste valida a identidade dos eventos e a sequência de blocos. Não usa o microfone nem o alto-falante.

| Marco | Tempo | Cache no marco |
| --- | ---: | ---: |
| 10 turnos | 57,66 s | 256,00 MiB |
| 25 turnos | 146,65 s | 255,90 MiB |
| 50 turnos | 294,60 s | 254,50 MiB |
| 100 turnos | 568,95 s | 256,16 MiB |
| 30 minutos | 314 turnos completos | |
| 60 minutos | 628 turnos completos, encerramento normal | |

A memória ativa entre turnos ficou em 1.580,86 MiB em todas as amostras. Pico Metal de 1.748,04 MiB. Cache observado de 246,62 a 256,42 MiB. O limite do alocador é aplicado no próximo pedido de alocação, o que explica pequenas ultrapassagens na amostra após o turno. RSS do worker de 36,58 a 262,50 MiB, mediana de 63,20 MiB. RSS e memória Metal são contabilizações diferentes e não devem ser somadas para inferir memória unificada total. O macOS indicou pressão normal em 601 amostras e moderada em 27. O swap usado passou de 1.559,12 para 1.555,25 MiB.

| Métrica digital | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| Reconhecimento no worker | 358 ms | 542 ms | 687 ms |
| Submissão até ao primeiro PCM | 1.212 ms | 3.048 ms | 3.238 ms |

O ASR teve WER de 8,56%, CER de 5,51%, 377 referências exatas em 628 e zero resultados vazios. Os turnos com erro de transcrição contam como execuções de resistência e como falhas de exatidão. Nas 125 perguntas sobre o prazo que chegaram corretamente ao modelo, as 125 respostas referiram sexta-feira. São cinco frases repetidas, portanto estas percentagens não estimam a precisão em conversa espontânea. O teste digital não separa a contribuição acústica de AEC e Silero. O cenário de 15 minutos com agente ativo e a verificação auditiva permanecem pendentes.

Reprodução do teste: `python tests/live-endurance.py <python-do-runtime> --turns 100 --minutes 60 --interval 1.5`, a partir de `codex/desktop/macos`.
