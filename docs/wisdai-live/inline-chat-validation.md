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
