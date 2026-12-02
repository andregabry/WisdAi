# Segurança e privacidade

O worker local se comunica por stdio. O despacho passa pela validação do Workspace e por sua política de autorizações. Transcrições persistem apenas quando a opção correspondente está ligada. As amostras de voz ficam fora do Git e o pipeline local não precisa transmiti-las. O encaminhamento para agentes externos depende do provedor oficial configurado.

Validação pendente inclui consentimento para transferência de contexto, desduplicação de operações, logs, desligamento do microfone em falhas, isolamento entre projetos e proteção contra instruções inseridas em resultados externos.
