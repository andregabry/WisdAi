# Arquitetura do WisdAI Live

O coordenador Swift gerencia a sessão e troca mensagens JSON por stdio com o worker Python. O AVAudioEngine captura e reproduz áudio no macOS. O Live converte a captura para PCM Float32 mono a 16 kHz e envia a fala ao fechar o turno. O worker faz reconhecimento e interpretação e devolve blocos de áudio a 24 kHz. O caminho atual é por turnos com saída incremental. A captura e a reprodução nativas podem operar juntas, mas os quadros de entrada não alimentam um modelo generativo duplex contínuo.

A ponte `WisdLiveCoreBridge` transforma pedidos estruturados em operações do Workspace. Projetos, permissões, tarefas e eventos continuam no Core. O motor Python não recebe capacidade de executar comandos ou manipular arquivos do projeto. Personalidade, preferências e identidade vocal vivem no cliente. Ver [pipeline](audio-pipeline.md) e [integração](tool-integration.md).
