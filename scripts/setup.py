"""Download pinned public GNM code and model files. No API token needed."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import file_digest
from pathlib import Path
from subprocess import run
import shutil

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".local"
CODE = CACHE / "GNM"
COMMIT = "69a73d4e70c0daacdb2af9e71cc8e52260868781"
CHUNK = 16 * 1024 * 1024
# path, length, SHA-256, Kaggle variation, Hugging Face backup
FILES = [
    ("gnm_head.npz", 53838789, "89bfb586614cf9baf7afbbe552877d6e96ea9d1877117fb8d01ebca0b0a2fc44",
     "gnm-v4/other/gnm_head_v4_0", "gnm-v4/resolve/8d61589a34a9d2edbaf29a36bf280421f3aab632/v4_0"),
    ("glr/metadata.json", 74506, "6e3426d4e9d84eeef0fc6fd29b00ed01ce7ea57d7da85e729a00c16bf41102b2",
     "glr-v4/tfLite/glr_head_small_v4_0", "glr-v4/resolve/e7139c988ea7c1c6f0fc481fc0a5d7198f0f217a/v4_0/tflite/glr_head_small"),
    ("glr/model.tflite", 33359088, "3bc19356b095dd4973e9781c771eb0838787f7dc5c3e1544b56c7670d01cb174",
     "glr-v4/tfLite/glr_head_small_v4_0", "glr-v4/resolve/e7139c988ea7c1c6f0fc481fc0a5d7198f0f217a/v4_0/tflite/glr_head_small"),
    ("gmr/metadata.json", 1615, "2f5a27643cbf29a6d534668f2228aa8b86e2d701e61c9c78d19225025dad15e8",
     "gmr-v4/tfLite/gmr_head_v4_0", "gmr-v4/resolve/d035e2875e132e7b82924862c5e05974b041364c/v4_0/tflite/gmr_head"),
    ("gmr/model.tflite", 1872660656, "6ad55f8ce0404940b7ac1da758ec7a663f7b433de20f6d3146c41506ddf7e877",
     "gmr-v4/tfLite/gmr_head_v4_0", "gmr-v4/resolve/d035e2875e132e7b82924862c5e05974b041364c/v4_0/tflite/gmr_head"),
]


def setup_code():
    if not (CODE / ".git").exists():
        run(["git", "init", "-q", str(CODE)], check=True)
    git = ["git", "-C", str(CODE)]
    revision = run([*git, "rev-parse", "HEAD"], capture_output=True, text=True)
    if revision.stdout.strip() == COMMIT and (CODE / "gnm/prediction/predictors/gmr.py").exists():
        return
    run([*git, "remote", "add", "origin", "https://github.com/google/GNM.git"], check=False)
    run([*git, "config", "remote.origin.promisor", "true"], check=True)
    run([*git, "config", "remote.origin.partialclonefilter", "blob:none"], check=True)
    run([*git, "fetch", "--depth", "1", "--filter=blob:none", "origin", COMMIT], check=True)
    run([*git, "sparse-checkout", "set", "gnm/shape", "gnm/prediction/models",
         "gnm/prediction/predictors", "gnm/prediction/fitter/sample_data/single_image"], check=True)
    run([*git, "checkout", "--detach", COMMIT], check=True)


def download(path, size, digest, kaggle, hf):
    target = CACHE / "models" / path
    target.parent.mkdir(parents=True, exist_ok=True)

    def verified(file):
        if not file.exists() or file.stat().st_size != size:
            return False
        with file.open("rb") as stream:
            return file_digest(stream, "sha256").hexdigest() == digest

    if verified(target):
        return
    print(f"{path} 다운로드 중 ({size / 1e6:.1f} MB)", flush=True)
    tmp = target.with_name(target.name + ".download")
    parts = list(range(0, size, CHUNK))
    urls = [f"https://api.kaggle.com/v1/models/google/{kaggle}/1/download/{target.name}",
            f"https://huggingface.co/google/{hf}/{target.name}"]

    def fetch(start):
        end = min(start + CHUNK, size) - 1
        part = tmp.with_suffix(f".chunk-{start}")
        if part.exists() and part.stat().st_size == end - start + 1:
            return part
        for url in urls:
            cmd = ["curl", "-fsSL", "--retry", "3", "--connect-timeout", "20",
                   "--speed-time", "60", "--speed-limit", "500", "-r",
                   f"{start}-{end}", url, "-o", str(part)]
            if run(cmd).returncode == 0 and part.stat().st_size == end - start + 1:
                return part
        raise OSError(f"모델 파일 다운로드 실패 {path} ({start})")

    with ThreadPoolExecutor(8) as workers, tmp.open("wb") as stream:
        for i, part in enumerate(workers.map(fetch, parts), 1):
            with part.open("rb") as source:
                shutil.copyfileobj(source, stream)
            print(f"\r  {path}  {i / len(parts):.0%}", end="", flush=True)
    print()
    for index in parts:
        tmp.with_suffix(f".chunk-{index}").unlink()
    if not verified(tmp):
        tmp.unlink()
        raise OSError(f"모델 파일 검증 실패 {path}")
    tmp.replace(target)


if __name__ == "__main__":
    CACHE.mkdir(exist_ok=True)
    setup_code()
    for item in FILES:
        download(*item)
    (CACHE / "ready").write_text(COMMIT)
    print("GNM Head v4 준비 완료")
