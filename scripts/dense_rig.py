"""Filter GLR v4 to rigid exterior skin on the matching GNM topology."""
import hashlib
import json
from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".local/GNM"))
from gnm.shape.gnm_numpy import GNM

source = ROOT / ".local/models"
head = GNM.from_custom_file(source / "gnm_head.npz")
meta = json.loads((source / "glr/metadata.json").read_text())
ids = np.array(meta["signatures"][0]["tasks"][0]["landmarks"]["landmark_indices"])
skin = head.vertex_groups[head.vertex_group_names.index("skin_exterior")]
rows = np.where((skin[ids] > 0) & (head.skinning_weights[1, ids] > .85))[0]
assert len(rows) == 525
# Pack material region runs for the oral cavity, which is not visible in a
# neutral camera frame. Tooth and gum geometry must use their own materials.
def runs(name):
    mask = head.vertex_groups[head.vertex_group_names.index(name)] > 0
    return np.flatnonzero(np.diff(np.r_[False, mask, False])).reshape(-1, 2).tolist()


data = dict(rows=rows.tolist(), vertices=ids[rows].tolist(), teeth=runs("teeth"),
            soft=runs("tongue") + runs("gums") + runs("mouth_sock"))
dest = ROOT / "src/web/data"
(dest / "dense.json").write_text(json.dumps(data, separators=(",", ":")) + "\n")
model = (source / "glr/model.tflite").read_bytes()
assert hashlib.sha256(model).hexdigest() == "3bc19356b095dd4973e9781c771eb0838787f7dc5c3e1544b56c7670d01cb174"
(dest / "glr-head-v4.tflite").write_bytes(model)
