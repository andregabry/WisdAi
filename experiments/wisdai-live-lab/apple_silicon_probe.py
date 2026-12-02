#!/usr/bin/env python3
"""Hardware, memory, thermal, and storage probe for Apple Silicon WisdAI Live benchmarks."""

from __future__ import annotations

import json
import os
import platform
import shutil
import subprocess
from dataclasses import asdict, dataclass

import mlx.core as mx


@dataclass
class HardwareProfileReport:
    chip_name: str
    architecture: str
    cpu_cores_total: int
    cpu_cores_perf: int
    cpu_cores_eff: int
    physical_ram_bytes: int
    physical_ram_gb: float
    metal_available: bool
    metal_recommended_working_set_bytes: int
    metal_recommended_working_set_gb: float
    metal_max_buffer_bytes: int
    vm_free_mb: float
    vm_active_mb: float
    vm_wired_mb: float
    vm_compressed_mb: float
    disk_free_gb: float
    recommended_profile: str
    os_version: str


def _sysctl_str(key: str, default: str = "") -> str:
    try:
        return subprocess.check_output(["sysctl", "-n", key], text=True).strip()
    except Exception:
        return default


def _sysctl_int(key: str, default: int = 0) -> int:
    val = _sysctl_str(key)
    try:
        return int(val)
    except ValueError:
        return default


def _vm_stat_mb() -> dict[str, float]:
    out = subprocess.check_output(["vm_stat"], text=True)
    page_size = 16384
    stats: dict[str, int] = {}
    for line in out.splitlines():
        if "page size of" in line:
            parts = line.split("page size of")[-1].strip().split()
            if parts and parts[0].isdigit():
                page_size = int(parts[0])
        elif ":" in line:
            k, v = line.split(":", 1)
            digits = v.strip().rstrip(".")
            if digits.isdigit():
                stats[k.strip()] = int(digits)
    mb = page_size / (1024 * 1024)
    return {
        "free": round(stats.get("Pages free", 0) * mb, 1),
        "active": round(stats.get("Pages active", 0) * mb, 1),
        "wired": round(stats.get("Pages wired down", 0) * mb, 1),
        "compressed": round(stats.get("Pages occupied by compressor", 0) * mb, 1),
    }


def classify_profile(ram_gb: float) -> str:
    if ram_gb < 12:
        return "Lightweight"
    if ram_gb < 20:
        return "Balanced"
    if ram_gb < 28:
        return "Performance"
    if ram_gb < 48:
        return "High Performance"
    return "Maximum Quality"


def collect_report() -> HardwareProfileReport:
    ram_bytes = _sysctl_int("hw.memsize")
    ram_gb = round(ram_bytes / (1024**3), 2)
    vm = _vm_stat_mb()
    disk = shutil.disk_usage(os.path.expanduser("~"))
    info = mx.device_info() if hasattr(mx, "device_info") else {}
    working_set = int(info.get("max_recommended_working_set_size", 0))
    return HardwareProfileReport(
        chip_name=_sysctl_str("machdep.cpu.brand_string", platform.processor()),
        architecture=str(info.get("architecture", platform.machine())),
        cpu_cores_total=_sysctl_int("hw.ncpu"),
        cpu_cores_perf=_sysctl_int("hw.perflevel0.logicalcpu"),
        cpu_cores_eff=_sysctl_int("hw.perflevel1.logicalcpu"),
        physical_ram_bytes=ram_bytes,
        physical_ram_gb=ram_gb,
        metal_available=bool(mx.metal.is_available()) if hasattr(mx, "metal") else False,
        metal_recommended_working_set_bytes=working_set,
        metal_recommended_working_set_gb=round(working_set / (1024**3), 2),
        metal_max_buffer_bytes=int(info.get("max_buffer_length", 0)),
        vm_free_mb=vm["free"],
        vm_active_mb=vm["active"],
        vm_wired_mb=vm["wired"],
        vm_compressed_mb=vm["compressed"],
        disk_free_gb=round(disk.free / (1024**3), 2),
        recommended_profile=classify_profile(ram_gb),
        os_version=platform.mac_ver()[0],
    )


if __name__ == "__main__":
    print(json.dumps(asdict(collect_report()), indent=2))
