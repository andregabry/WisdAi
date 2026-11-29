# Viabilidade dos motores

LFM3-Audio-2B-MLX-4bit é o motor de desenvolvimento atual porque roda offline no M2 e seu worker já está integrado. O app usa ASR, interpretação e síntese incremental no mesmo worker. Isso difere do Speech-to-Speech generativo bidirecional em streaming exigido para a aceitação final.

PersonaPlex permanece candidato ao duplex. O laboratório herdado mediu quatro camadas e estimou os custos das 32 camadas. Essa medição não comprova viabilidade do modelo completo, naturalidade em PT-BR nem coexistência com agentes em 8 GB. Ver [investigação](personaplex-mlx-investigation.md).
