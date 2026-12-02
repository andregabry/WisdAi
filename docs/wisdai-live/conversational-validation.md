# WisdAI Live — validação conversacional

| Área | Estado | Evidência e limite |
| --- | --- | --- |
| Captura e conversão | Implementado e validado | O laboratório reproduziu e corrigiu a saída mono nula do VPIO. A regressão cobre seleção em buffers de sete canais. A troca automática exige três buffers em que o canal mapeado permanece em zero e outro contém sinal. Falta a matriz física de dispositivos. |
| Reconhecimento PT-BR | Implementado, aguardando validação | O LFM3 reconhece a frase de teste digital. Num ensaio acústico anterior, a transcrição divergiu da referência. A hipótese de qualidade do áudio, AEC ou segmentação permanece aberta. A revisão limita a cauda após o último frame vocal a 160 ms para excluir o restante da espera de endpoint. |
| Conversação e naturalidade | Parcialmente implementado | Conversas sem ferramentas usam um prompt mais curto, com referências, correções e mudança de assunto. Prosódia, pronúncia e dez turnos humanos dependem da sessão assistida. |
| Contexto e histórico | Implementado, aguardando validação | A voz segue a conversa selecionada ao enviar um turno. O contexto usa a conversa textual e o histórico conforme as preferências de retenção. A validação completa exige alternar texto e voz na mesma sessão. |
| Reprodução e interrupção | Implementado, aguardando validação | Core Audio renderizou PCM real. VPIO mantém captura simultânea. Cancelamentos distintos deixam de invalidar uns aos outros. A latência acústica de interrupção em voz baixa exige medição física. |
| Ferramentas e concorrência | Parcialmente implementado | O worker serializa inferências e o cancelamento chega por uma via imediata. A execução de agentes permanece no Core. Avisos de conclusão, aprovação e falha aguardam uma pausa para falar. A execução real durante uma conversa ainda precisa de validação. |
| Memória | Parcialmente implementado | Testes no M2 com 8 GiB confirmaram o LFM3 e o Silero no teste de voz. Falta a medição total durante uso prolongado com um agente ativo. |
| Interface e privacidade | Implementado e validado | A interface de voz continua integrada ao chat. O diagnóstico usa métricas numéricas e o teste usa fala sintética. |
| JARVIS e ULTRON | Parcialmente implementado | As amostras locais de JARVIS foram localizadas e continuam excluídas do Git. O perfil ULTRON usa instruções vocais próprias e fica sem a referência JARVIS. A distinção de timbre e a identidade condicionada precisam de avaliação auditiva. |
| Estabilidade | Implementado, aguardando validação | A regressão cobre recuperação e cancelamento. Falta uma sessão de pelo menos 15 minutos e a liberação física do microfone ao fechar. |
| Full-duplex generativo | Não implementado | O motor atual opera por turnos, com síntese incremental e captura simultânea. A pesquisa abaixo não comprovou uma alternativa para o perfil de 8 GiB e PT-BR. |

## Motores e voz

LFM3 Audio 4-bit dispõe de MLX, reconhecimento, síntese e integração com ferramentas. O WisdAI usa ASR, interpretação e TTS separados. A inferência do turno permanece local e o mecanismo de cancelamento bloqueia resultados obsoletos. [Liquid AI LFM3 Audio](https://huggingface.co/LiquidAI/LFM3-Audio-2B)

PersonaPlex e Moshi foram concebidos para conversação bidirecional. As publicações de origem descrevem suporte em inglês. Moshi tem implementação MLX. O ensaio parcial já existente no repositório para PersonaPlex INT4 extrapolou cerca de 3,9 GiB para pesos e 1 GiB de cache, antes de incluir o restante do pipeline. Isso não mede um modelo completo nem o consumo energético. A evidência disponível não justifica mudar o motor PT-BR de produção. [PersonaPlex](https://huggingface.co/nvidia/personaplex-7b-v1) · [Moshi](https://github.com/kyutai-labs/moshi/blob/main/FAQ.md) · [Moshi MLX](https://github.com/kyutai-labs/moshi/blob/main/moshi_mlx/README.md)

Qwen3-TTS Base oferece condicionamento de falante com pesos Apache 2.0. O perfil experimental existente pode usar a referência autorizada local. A fala padrão mantém o LFM3 com direções diferentes de estilo para cada personalidade, e a troca não inicia outro worker. [Qwen3-TTS Base](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base)

## Benchmark local

Em 24 turnos digitais com a mesma frase como controle, no M2 de 8 GiB, as distribuições por posto mais próximo foram as seguintes.

| Medida | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| Envio ao reconhecimento | 348 ms | 441 ms | 684 ms |
| Envio ao primeiro render | 536,6 ms | 647,6 ms | 900,6 ms |

O pico Metal do worker foi 1.683,7 MiB. As medições começam no envio do PCM após o endpoint e excluem espera de fim de fala, caminho acústico e decisões abertas do modelo, pois a pergunta de teste segue o caminho determinístico de verificação do microfone. A medição anterior de 1,67–1,90 s aguardava todos os blocos antes de os enfileirar. O harness agora envia cada bloco ao Core Audio imediatamente. A diferença entre esses resultados mede também a mudança do harness. Com 24 observações, P99 corresponde ao máximo observado. A meta de ASR abaixo de 300 ms ainda não foi alcançada nesse teste.

O diagnóstico da sessão mede o tempo desde o último frame classificado como fala, do preparo de contexto e da decisão no worker, além do tempo até ao render. O tempo de esvaziamento do buffer durante a interrupção não é uma medida acústica de corte no alto-falante.

## Revisão instalada

O build `5d22f53` foi compilado, verificado e instalado em Aplicativos. Passaram StateSmoke, RecoverySmoke, os dez cenários Silero, ciclo de vida offline do chat e o teste do worker LFM3 com cancelamentos consecutivos, intenção de ferramenta, reconhecimento PT-BR e recuperação da referência textual «Aurora». O carregamento a frio nesse teste levou 3,43 s. A meta de inicialização com o modelo já residente ainda não foi medida separadamente.

No teste local do modo híbrido, JARVIS com a referência autorizada produziu sete blocos e entregou o primeiro em 1.028 ms. ULTRON usou LFM3 sem a referência JARVIS e produziu oito blocos, com o primeiro em 468 ms. O processo híbrido atingiu 3.879,2 MiB de pico Metal cumulativo e manteve os pesos carregados durante as duas sínteses. Os números mostram custo e funcionamento do encaminhamento, sem avaliar semelhança vocal, expressividade ou pronúncia. O LFM3 permanece como padrão. Os áudios do teste não foram guardados nem publicados.
