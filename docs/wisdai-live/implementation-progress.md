# Progresso

O checkout começou em `feature/wisdai-live-rebuild` no commit `e9aa33e`, com o Live e o laboratório locais herdados do Antigravity. A branch de backup guarda o subsistema antigo. O Live herdado já incluía AVAudioEngine, UI SwiftUI, ponte para o Core, perfis e um worker LFM3.

A primeira rodada corrigiu a aceitação de eventos atrasados, o estado de inicialização e a detecção de encerramento do worker. Tornou explícita a migração de preferências legadas e corrigiu a sintaxe do cliente Windows. Evidências e pendências ficam em [Testes](test-results.md) e [Aceitação](release-checklist.md).

O bundle inclui `WisdAILiveRuntime/prepare_runtime.py`. Um Python 3.12 ARM64 pode executar o script para criar o ambiente em `~/Library/Application Support/WisdAI/Live/.venv`. Use `--download-model` para autorizar separadamente o download do LFM3 com licença LFM 1.0. O provisionador fixa a revisão e valida SHA-256 dos dois arquivos de pesos. O worker inicia com Hugging Face offline e usa somente os pesos da revisão esperada. O procedimento de primeira instalação das dependências em perfil limpo ainda precisa ser exercitado.
