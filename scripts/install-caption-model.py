"""Install verified MLX and Qwen3-ASR assets. No package manager or app-time downloads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
runtime = root / ".build" / "CaptionASR"
models = Path.home() / "Library" / "Application Support" / "Translator" / "ASR"
repo = "https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-4bit/resolve/78a389c776a5483b2d0d4ea5494e11012e0d6159/"
wheel = ("https://files.pythonhosted.org/packages/ca/61/"
         "cf1053951a27d0026b634f4ad46b860ff082404c44836e24a6af7ea80d0e/"
         "mlx_metal-0.33.0-py3-none-macosx_26_0_arm64.whl")
assets = {
    "model.safetensors": (repo + "model.safetensors", "9848eaf7a5c1589c671b35035ac27b72e248dd0c604eacae547e7e403d29db45"),
    "vocab.json": (repo + "vocab.json", "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
    "metal.whl": (wheel, "a9d7fdb8586e99280ab25e3d9b978a00951f8147e8f23e2cec54c85bbd299fb7"),
}


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1048576), b""):
            result.update(block)
    return result.hexdigest()


def acquire(dest, local):
    url, expected = assets[dest.name]
    if dest.exists() and digest(dest) == expected:
        return
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        path = Path(tmp) / dest.name
        if local:
            shutil.copyfile(local / dest.name, path)
        else:
            subprocess.run(["/usr/bin/curl", "--proto", "=https", "--proto-redir", "=https",
                            "-fL", "--retry", "3", "-o", str(path), url], check=True)
        if digest(path) != expected:
            raise ValueError(f"Unexpected SHA-256 for {dest.name}")
        os.replace(path, dest)


def vocabulary(path):
    # Reverse byte-level BPE's printable alphabet. The helper only decodes.
    raw = [i for i in range(256) if 33 <= i <= 126 or 161 <= i <= 172 or 174 <= i <= 255]
    decode = {chr(b): b for b in raw}
    decode.update({chr(i+256): b for i,b in enumerate(x for x in range(256) if x not in raw)})
    items = json.loads(path.read_bytes())
    with tempfile.TemporaryDirectory(dir=models) as tmp:
        out = Path(tmp) / "tokens.bin"
        with out.open("wb") as file:
            for word, _ in sorted(items.items(), key=lambda p: p[1]):
                data = bytes(decode[x] for x in word)
                file.write(struct.pack("<H",len(data)) + data)
        if digest(out) != "7613b459c6de84de3cda410b3b6fada1de8b7f79a5a37662ce1dd3aedb5c8825":
            raise ValueError("Unexpected vocabulary")
        os.replace(out, models / out.name)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--from-dir", type=Path, help="Local directory containing model.safetensors, vocab.json and metal.whl")
    args = p.parse_args()
    runtime.mkdir(parents=True, exist_ok=True)
    models.mkdir(parents=True, exist_ok=True)
    acquire(runtime / "metal.whl", args.from_dir)
    subprocess.run([str(root / "scripts" / "build-caption-asr.sh")], check=True)
    acquire(models / "vocab.json", args.from_dir)
    vocabulary(models / "vocab.json")
    acquire(models / "model.safetensors", args.from_dir)
    print("Qwen3-ASR 1.7B and MLX verified. Run ./scripts/build.sh to include the local helper.")
