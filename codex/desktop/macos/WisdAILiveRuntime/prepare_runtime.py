#!/usr/bin/env python3
"""Explicitly provision the WisdAI Live Python environment and model cache."""
import argparse
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import venv

MODEL = "LiquidAI/LFM3-Audio-2B-MLX-4bit"
REVISION = "221ddc778422af5354d689b450f1a5e21d2b5616"
WEIGHTS = {
    "model.safetensors": "ac01db0824e35fcfa15373ea2702ae383450b60c1e8c887f8f528766d21486f7",
    "audio_tokenizer/model.safetensors": "45984a872fdcf0b94cd0ec68822bbf26f0c6fcb580cfaba0f7fa3ee60355137f",
}


def verified_model_path(*, local_only: bool, verify_weights: bool = False) -> str:
    from huggingface_hub import snapshot_download

    path = Path(snapshot_download(
        repo_id=MODEL, revision=REVISION, local_files_only=local_only,
        token=False, allow_patterns=["*.json", "*.jinja", "*.safetensors"],
    ))
    for name, expected in WEIGHTS.items():
        weight = path / name
        if not weight.is_file():
            raise FileNotFoundError(f"Peso ausente: {name}")
        if verify_weights:
            with weight.open("rb") as handle:
                if hashlib.file_digest(handle, "sha256").hexdigest() != expected:
                    raise ValueError(f"SHA-256 inválido: {name}")
    return str(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-cache", action="store_true", help="Verifica somente os pesos existentes, offline.")
    parser.add_argument("--download-model", action="store_true", help="Autoriza baixar os pesos LFM 1.0 (~1,73 GB).")
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("É necessário macOS ARM64.")
    if sys.version_info[:2] != (3, 12):
        parser.error("Use Python 3.12 ARM64.")
    if int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"])) < 8 * 1024**3:
        parser.error("São necessários pelo menos 8 GB de memória unificada.")
    if args.verify_cache and args.download_model:
        parser.error("Escolha apenas uma operação de modelo.")
    if args.verify_cache:
        verified_model_path(local_only=True, verify_weights=True)
        print("Pesos LFM3 verificados.")
        return

    support = Path.home() / "Library/Application Support/WisdAI/Live"
    cache = Path(os.environ.get("HF_HUB_CACHE", Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface")) / "hub")).expanduser()
    for path in (support, cache) if args.download_model else (support,):
        parent = next(parent for parent in (path, *path.parents) if parent.exists())
        if shutil.disk_usage(parent).free < (4 if args.download_model else 2) * 1024**3:
            parser.error("Espaço insuficiente para provisionar o runtime.")
    environment = support / ".venv"
    python = environment / "bin/python3"
    if not python.is_file():
        venv.create(environment, with_pip=True)
    subprocess.run(
        [str(python), "-m", "pip", "install", "--only-binary=:all:",
         "mlx==0.32.5", "mlx-audio==0.6.8", "numpy==2.5.5", "huggingface-hub==2.5.0"],
        check=True,
    )
    if args.download_model:
        command = "import prepare_runtime; prepare_runtime.verified_model_path(local_only=False, verify_weights=True)"
        subprocess.run([str(python), "-c", command], cwd=Path(__file__).resolve().parent, check=True)
        print("Pesos LFM3 verificados.")
    print(f"Runtime: {environment}")


if __name__ == "__main__":
    main()
