# WisdAI Live no chat

## Interface

A camada imersiva anterior era um overlay de `DesktopShell`, dentro da janela principal. O overlay foi removido. `chatComposer` coloca a esfera circular de 90 pontos, com 18 pontos de espaçamento, sobre o composer usado tanto na tela inicial quanto em chats existentes. O histórico, a navegação e a sidebar continuam no layout. Os controles de alto-falante, microfone e encerramento ocupam a extremidade do mesmo composer. A escolha da personalidade permanece nas configurações gerais. Navegar para outro chat, projeto ou área encerra a sessão anterior de voz sem cancelar tarefas do Core.

## Diagnóstico funcional

O microfone e os alto-falantes integrados estavam configurados como padrão a 48 kHz. O bundle instalado usa `local.wisdai.desktop` e contém `NSMicrophoneUsageDescription`. Identificar os dispositivos e o bundle não comprova a autorização TCC nem a captura e saída acústicas.

A revisão do pipeline encontrou dois caminhos concretos de falha. Se o conversor não pudesse ser criado, o tap enfileirava áudio bruto do dispositivo como se já fosse PCM mono a 16 kHz. Se a Voice Processing I/O fosse habilitada mas falhasse ao iniciar o grafo, o app não tentava novamente com o grafo de áudio padrão. A conversão agora é obrigatória e o app tenta uma vez sem processamento de voz quando o grafo VPIO falha. O encerramento de rota e o timeout de 45 segundos têm diagnóstico explícito.

A presença de quadros PCM convertidos passou a ser condição para indicar escuta após o carregamento do modelo. A indicação de fala exige quadros entregues ao renderizador do Core Audio. As configurações registram a taxa de cada dispositivo, amostras recebidas e renderizadas, estado de VPIO e tempo entre o envio do turno capturado e o primeiro render. Este último exclui o tempo de detecção de fim de fala e a latência acústica posterior ao render. Não é uma medida completa de microfone a alto-falante.

## Modelo e aceitação

O modelo continua LFM3-Audio-2B-MLX-4bit, licença LFM 1.0, revisão `221ddc778422af5354d689b450f1a5e21d2b5616`. O app usa reconhecimento por turno, decisão de resposta e geração em blocos. O AVAudioEngine permite captura enquanto reproduz, mas o worker não faz inferência generativa bidirecional contínua. A identidade visual das duas personalidades é distinta. A identidade vocal, a naturalidade prolongada e o duplex generativo continuam pendentes.

- [Modelo LFM3 em MLX da Liquid AI](https://huggingface.co/LiquidAI/LFM3-Audio-2B-MLX-4bit)
- [PersonaPlex da NVIDIA](https://github.com/NVIDIA/personaplex)

O anexo recebido continha apenas o texto. A comparação direta com a segunda imagem exige a própria imagem. A sessão do macOS reportou automação de interface desativada. Testes que dependem de clique, permissão de microfone, fala física, saída audível, interrupção física, continuidade de dez turnos e quinze minutos de carga não foram aprovados por inferência a partir do worker.

## Resultados da revisão

- StateSmoke e RecoverySmoke passaram, com teste novo de descarte de um transiente e aceitação de uma palavra curta.
- O caso de estresse com dez prompts textuais revelou ferramentas indevidas em duas perguntas comuns e depois atingiu timeout. Na revalidação dirigida, as duas perguntas geraram respostas de conversa sem ferramentas, mesmo com contexto de projeto e Codex. A solicitação explícita ao Codex gerou exatamente um despacho, que não foi executado durante o teste do worker.
- O teste de fala digital PT-BR reconheceu a pergunta e produziu resposta PCM; as duas medições de síntese deram 166,7 e 156,9 ms até o primeiro bloco, com pico de 1668,1 MB Metal. Estes tempos continuam restritos ao worker.
- A prévia AppKit usa a hierarquia SwiftUI do app e mensagens descartáveis. Ela verifica a disposição da sidebar, do histórico, da esfera e dos controles, sem substituir a captura da sessão ativa.
- Bundle ARM64 de `6dc480d` compilado, assinado localmente, verificado e instalado em paralelo em Aplicativos com o nome WisdAI Live Chat. A instância anterior estava aberta. O instalador ficou em `dist/WisdAI-Live-Chat.dmg`.
- RecoveryLive executou a tarefa descartável pela ponte de voz com dois turnos da assinatura oficial. Confirmou troca de modelo, mesma conversa, três testes aprovados e limpeza da conversa descartável. Foi exercitado separadamente do teste de entrada falada.
