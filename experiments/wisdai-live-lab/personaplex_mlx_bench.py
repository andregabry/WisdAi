#!/usr/bin/env python3
"""Reproducible MLX Apple Silicon benchmark for PersonaPlex / Moshi & LFM3-Audio topologies.

Uses exact upstream layer shapes from `NVIDIA/personaplex` (dim=4096, 32L temporal +
1024d 6L DepFormer x 16 steps + Mimi 24kHz/12.5Hz) and `LiquidAI/LFM3-Audio-2B`
(dim=2048, 24L hybrid backbone + 1024d 3L DepthFormer + 768d 17L encoder) inside
Apple MLX Metal GPU, measuring real step latencies (P50/P95/P99) and Metal allocations
without exceeding safe 8 GB memory limits.
"""

from __future__ import annotations

import json
import math
import time
import urllib.request
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import sentencepiece as spm


class CausalBlock(nn.Module):
    """Representative RMSNorm + causal GQA self-attention + SwiGLU block matching Moshi/PersonaPlex."""

    def __init__(self, dim: int, heads: int, kv_heads: int, head_dim: int, ffn_dim: int):
        super().__init__()
        self.heads = heads
        self.kv_heads = kv_heads
        self.head_dim = head_dim
        self.norm1 = nn.RMSNorm(dim)
        self.q_proj = nn.Linear(dim, heads * head_dim, bias=False)
        self.k_proj = nn.Linear(dim, kv_heads * head_dim, bias=False)
        self.v_proj = nn.Linear(dim, kv_heads * head_dim, bias=False)
        self.o_proj = nn.Linear(heads * head_dim, dim, bias=False)
        self.norm2 = nn.RMSNorm(dim)
        self.gate = nn.Linear(dim, ffn_dim, bias=False)
        self.up = nn.Linear(dim, ffn_dim, bias=False)
        self.down = nn.Linear(ffn_dim, dim, bias=False)
        self.rope = nn.RoPE(head_dim, traditional=True, base=10000.0)

    def __call__(self, x: mx.array, cache: tuple[mx.array, mx.array] | None = None):
        b, l, _ = x.shape
        h = self.norm1(x)
        q = self.q_proj(h).reshape(b, l, self.heads, self.head_dim).transpose(0, 2, 1, 3)
        k = self.k_proj(h).reshape(b, l, self.kv_heads, self.head_dim).transpose(0, 2, 1, 3)
        v = self.v_proj(h).reshape(b, l, self.kv_heads, self.head_dim).transpose(0, 2, 1, 3)
        offset = cache[0].shape[2] if cache is not None else 0
        q = self.rope(q, offset=offset)
        k = self.rope(k, offset=offset)
        if cache is not None:
            k = mx.concatenate([cache[0], k], axis=2)
            v = mx.concatenate([cache[1], v], axis=2)
        attn = mx.fast.scaled_dot_product_attention(q, k, v, scale=1.0 / math.sqrt(self.head_dim))
        attn = attn.transpose(0, 2, 1, 3).reshape(b, l, self.heads * self.head_dim)
        x = x + self.o_proj(attn)
        h2 = self.norm2(x)
        x = x + self.down(nn.silu(self.gate(h2)) * self.up(h2))
        return x, (k, v)


def summarize_ms(samples: list[float]) -> dict[str, float]:
    arr = np.array(samples, dtype=np.float64)
    return {
        "p50_ms": round(float(np.percentile(arr, 50)), 2),
        "p95_ms": round(float(np.percentile(arr, 95)), 2),
        "p99_ms": round(float(np.percentile(arr, 99)), 2),
        "mean_ms": round(float(arr.mean()), 2),
    }


def benchmark_stack(
    name: str,
    total_layers: int,
    sample_layers: int,
    dim: int,
    heads: int,
    kv_heads: int,
    head_dim: int,
    ffn_dim: int,
    quant_bits: int | None,
    group_size: int,
    ctx_prefill: int = 256,
    steps: int = 30,
) -> dict:
    mx.clear_cache()
    layers = [CausalBlock(dim, heads, kv_heads, head_dim, ffn_dim) for _ in range(sample_layers)]
    if quant_bits in (4, 8):
        for blk in layers:
            nn.quantize(blk, bits=quant_bits, group_size=group_size)
    mx.eval([blk.parameters() for blk in layers])

    sample_mem_bytes = mx.get_active_memory()
    est_full_weights_mb = (sample_mem_bytes / sample_layers) * total_layers / (1024**2)

    caches = [None] * sample_layers
    x_prefill = mx.random.normal((1, ctx_prefill, dim), dtype=mx.float16)

    def run_pass(inp: mx.array):
        h = inp
        new_caches = []
        for idx, blk in enumerate(layers):
            h, caches[idx] = blk(h, caches[idx])
            new_caches.append(caches[idx])
        return h

    # Prefill timing
    t0 = time.perf_counter()
    h = run_pass(x_prefill)
    mx.eval(h)
    prefill_ms = (time.perf_counter() - t0) * 1000.0

    # Warmup steps
    tok = mx.random.normal((1, 1, dim), dtype=mx.float16)
    for _ in range(4):
        h = run_pass(tok)
        mx.eval(h)

    step_times = []
    for _ in range(steps):
        t_s = time.perf_counter()
        h = run_pass(tok)
        mx.eval(h)
        step_times.append((time.perf_counter() - t_s) * 1000.0)

    stats = summarize_ms(step_times)
    scale = total_layers / sample_layers
    est_full_step_p50_ms = round(stats["p50_ms"] * scale, 2)
    est_full_step_p95_ms = round(stats["p95_ms"] * scale, 2)
    peak_mb = round(mx.get_peak_memory() / (1024**2), 1)
    kv_2048_mb = round(total_layers * 2 * kv_heads * head_dim * 2048 * 2 / (1024**2), 1)

    del layers, caches, x_prefill, h
    mx.clear_cache()

    return {
        "name": name,
        "quant_bits": quant_bits or 16,
        "sample_layers": sample_layers,
        "total_layers": total_layers,
        "measured_sample_weights_mb": round(sample_mem_bytes / (1024**2), 1),
        "estimated_full_backbone_weights_mb": round(est_full_weights_mb, 1),
        "estimated_kv_cache_2048_mb": kv_2048_mb,
        "peak_sample_metal_mb": peak_mb,
        "measured_sample_prefill_ms": round(prefill_ms, 2),
        "estimated_full_prefill_256_ms": round(prefill_ms * scale, 2),
        "measured_sample_step": stats,
        "estimated_full_step_p50_ms": est_full_step_p50_ms,
        "estimated_full_step_p95_ms": est_full_step_p95_ms,
    }


def benchmark_tokenizer_ptbr(lab_dir: Path) -> dict:
    tok_path = lab_dir / "tokenizer_spm_32k_3.model"
    if not tok_path.exists():
        urllib.request.urlretrieve(
            "https://huggingface.co/kyutai/moshiko-mlx-q4/resolve/main/tokenizer_spm_32k_3.model",
            tok_path,
        )
    sp = spm.SentencePieceProcessor(str(tok_path))
    en_phrases = [
        "Can you check the repository and fix the backend tests?",
        "I am compiling the macOS application and running integration checks.",
        "Stop talking, cancel the current task and show git status.",
    ]
    pt_phrases = [
        "JARVIS, verifica o projeto WisdFin e pede ao Antigravity para corrigir os erros do backend.",
        "Estou compilando a aplicacao macOS e executando os testes de integracao agora.",
        "Para tudo, cancela a tarefa atual e me mostra o git status com a configuracao SSH.",
    ]
    en_tokens = sum(len(sp.encode(p)) for p in en_phrases)
    pt_tokens = sum(len(sp.encode(p)) for p in pt_phrases)
    en_words = sum(len(p.split()) for p in en_phrases)
    pt_words = sum(len(p.split()) for p in pt_phrases)
    return {
        "tokenizer_file": tok_path.name,
        "vocab_size": sp.vocab_size(),
        "en_tokens_per_word": round(en_tokens / en_words, 2),
        "ptbr_tokens_per_word": round(pt_tokens / pt_words, 2),
        "ptbr_fragmentation_overhead_pct": round(((pt_tokens / pt_words) / (en_tokens / en_words) - 1.0) * 100.0, 1),
        "ptbr_sample_pieces": sp.encode(pt_phrases[0], out_type=str),
    }


def main() -> None:
    lab_dir = Path(__file__).resolve().parent
    results = {
        "benchmarks": [
            benchmark_stack(
                name="PersonaPlex_7B_Temporal_INT4",
                total_layers=32,
                sample_layers=4,
                dim=4096,
                heads=32,
                kv_heads=32,
                head_dim=128,
                ffn_dim=11264,
                quant_bits=4,
                group_size=64,
            ),
            benchmark_stack(
                name="PersonaPlex_7B_Temporal_INT8",
                total_layers=32,
                sample_layers=4,
                dim=4096,
                heads=32,
                kv_heads=32,
                head_dim=128,
                ffn_dim=11264,
                quant_bits=8,
                group_size=64,
            ),
            benchmark_stack(
                name="PersonaPlex_DepFormer_PerStep_INT8",
                total_layers=6,
                sample_layers=6,
                dim=1024,
                heads=16,
                kv_heads=16,
                head_dim=64,
                ffn_dim=2816,
                quant_bits=8,
                group_size=64,
                ctx_prefill=16,
                steps=48,
            ),
            benchmark_stack(
                name="LFM3_Audio_2B_Backbone_INT4",
                total_layers=24,
                sample_layers=8,
                dim=2048,
                heads=16,
                kv_heads=4,
                head_dim=128,
                ffn_dim=7680,
                quant_bits=4,
                group_size=64,
            ),
        ],
        "tokenizer_ptbr_audit": benchmark_tokenizer_ptbr(lab_dir),
    }
    out_path = lab_dir / "mlx_feasibility_results.json"
    out_path.write_text(json.dumps(results, indent=2), encoding="utf-8")
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
