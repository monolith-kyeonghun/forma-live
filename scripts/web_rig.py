"""Build the on-device GNM identity and expression bases for the web editor."""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".local/GNM"))
from gnm.shape import gnm_landmarks, gnm_numpy

out = ROOT / "src/web/data"
out.mkdir(exist_ok=True, parents=True)
head = gnm_numpy.GNM.from_custom_file(ROOT / ".local/models/gnm_head.npz")
landmarks = gnm_landmarks.load_landmarks(gnm_landmarks.GNMLandmarksType.HEAD_SPARSE_68)
ios = ROOT / "ios/FormaLive/Resources"
rig = json.loads((ios / "LiveRig.json").read_text())
n = rig["count"]
assert np.allclose(head.template_vertex_positions * 1000,
                   np.fromfile(ROOT / "public/head.bin", "<f4", n * 3).reshape(n, 3))

# Quantize each displacement field independently so small eyelid movements
# retain the same relative precision as the broad displacements of the jaw.
def pack(key, data):
    scales = abs(data).max(axis=(1, 2)) / 127
    assert np.all(scales > 0)
    packed = np.rint(data / scales[:, None, None]).astype("i1")
    (out / (key + ".bin")).write_bytes(packed.tobytes())
    return scales.tolist()

animation = np.fromfile(ios / "LiveRig.bin", "<f2", n * 4 * len(rig["tracking"]),
                        offset=rig["blocks"]["morphs"][0]).reshape(-1, n, 4)
meta = dict(tracking=rig["tracking"], motion=pack("motion", animation[:, :, :3].astype("f")),
            shape=pack("shape", head.vertex_identity_basis[:80] * 1000),
            indices=landmarks.indices.tolist(), weights=landmarks.weights.tolist())
(out / "rig.json").write_text(json.dumps(meta, separators=(",", ":")) + "\n")
