# PersonaPlex em Apple Silicon

O código oficial da NVIDIA é a referência do modelo e das licenças. Moshi fornece a arquitetura e o codec Mimi. Há ports comunitários para Metal via MLX e MLX Swift, incluindo pesos INT4 e INT8. A descrição de um port comunitário informa cerca de 8 GB para INT4, sem estabelecer margem para o macOS, os agentes ou conversação prolongada. O projeto mantém a integração PersonaPlex como pendente de validação.

A comparação deve medir pesos, codec, KV cache, memória do processo, velocidade dos quadros, PT-BR, condicionamento e estabilidade do modelo completo. O laboratório parcial em `experiments/wisdai-live-lab/personaplex_mlx_bench.py` é a referência local. A instalação e os pesos do candidato não foram baixados nesta rodada.

- [NVIDIA PersonaPlex](https://github.com/NVIDIA/personaplex)
- [Kyutai Moshi](https://github.com/kyutai-labs/moshi)
- [MLX](https://github.com/ml-explore/mlx)
- [MLX Swift](https://github.com/ml-explore/mlx-swift)
- [Port comunitário MLX](https://github.com/Acelogic/personaplex-mlx)
