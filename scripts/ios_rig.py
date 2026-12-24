"""Package Google's GNM OpenXR Head for Forma Live. All units are millimeters."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / '.local/GNM'))
from gnm.shape.gnm_numpy import GNM

OUT = ROOT / 'ios/FormaLive/Resources'
SOURCE = ROOT / '.local/models/gnm_openxr_head.npz'
CHECKSUM = '92b12b276fa9612c529ff58ff68847691ba31ec3551f498f8f7e32a5dc544229'
if not SOURCE.exists():
    subprocess.run(['curl', '-fLsS', '--retry', '3', '-o', str(SOURCE),
                    'https://api.kaggle.com/v1/models/google/gnm-v4/other/gnm_openxr_head_v4_0/1/download/gnm_openxr_head.npz'], check=True)
if hashlib.sha256(SOURCE.read_bytes()).hexdigest() != CHECKSUM:
    raise ValueError('GNM OpenXR model checksum mismatch')
head = GNM.from_custom_file(SOURCE)
schema = json.loads((ROOT / 'src/mesh.json').read_text())
n = schema['points']
with (ROOT / 'public/head.bin').open('rb') as core:
    base = np.fromfile(core, '<f4', n * 3).reshape(n, 3)
    quads = np.fromfile(core, '<u2', schema['quads'] * 4).reshape(-1, 4)
    ao = np.fromfile(core, 'u1', n) / 255
    edits = np.fromfile(core, '<i2').reshape(-1, n, 3) / 32
assert np.allclose(head.template_vertex_positions * 1000, base)
assert len(edits) == len(schema['channels'])

# ARKit coefficient -> OpenXR target(s). Joint gaze is also applied in Metal.
channels = {}
for side, s, outward, inward in [('Left', 'l', 'left', 'right'), ('Right', 'r', 'right', 'left')]:
    for key, target, gain in [
        ('browDown','brow_lowerer',.9), ('browOuterUp','outer_brow_raiser',1.0),
        ('cheekSquint','cheek_raiser',.65), ('eyeBlink','eyes_closed',1.0),
        ('eyeSquint','lid_tightener',.65), ('eyeWide','upper_lid_raiser',1.15),
        ('eyeLookUp','eyes_look_up',.9), ('eyeLookDown','eyes_look_down',.75),
        ('eyeLookOut','eyes_look_'+outward,.75), ('eyeLookIn','eyes_look_'+inward,.75),
        ('mouthDimple','dimpler',.55), ('mouthFrown','lip_corner_depressor',.85),
        ('mouthLowerDown','lower_lip_depressor',.66), ('mouthPress','lip_pressor',.7),
        ('mouthSmile','lip_corner_puller',.74), ('mouthStretch','lip_stretcher',.7),
        ('mouthUpperUp','upper_lip_raiser',.85), ('noseSneer','nose_wrinkler',.72)
    ]:
        channels[key+side] = (gain, [target+'_'+s])
channels.update({
    'browInnerUp': (1., ['inner_brow_raiser_l','inner_brow_raiser_r']),
    'cheekPuff': (.90, ['cheek_puff_l','cheek_puff_r']),
    'jawOpen': (1.12, ['jaw_drop']), 'jawLeft': (.85, ['jaw_sideways_left']),
    'jawRight': (.85, ['jaw_sideways_right']), 'jawForward': (.75, ['jaw_thrust']),
    'mouthClose': (.85, ['lips_toward']),
    'mouthFunnel': (.62, ['lip_funneler_lb','lip_funneler_rb','lip_funneler_lt','lip_funneler_rt']),
    'mouthLeft': (.55, ['mouth_left']), 'mouthRight': (.55, ['mouth_right']),
    'mouthPucker': (.87, ['lip_pucker_l','lip_pucker_r']),
    'mouthRollLower': (.68, ['lip_suck_lb','lip_suck_rb']),
    'mouthRollUpper': (.68, ['lip_suck_lt','lip_suck_rt']),
    'mouthShrugLower': (.72, ['chin_raiser_b']), 'mouthShrugUpper': (.68, ['chin_raiser_t']),
    'tongueOut': (.9, ['tongue_out'])
})
assert len(channels) == 52
basis = dict(zip(head.expression_names, head.expression_basis))
morphs = [sum(basis[name] for name in names) * (1000 * scale) for scale, names in channels.values()]
triangles = np.concatenate([quads[:,[0,1,2]], quads[:,[0,2,3]]])
edges = np.concatenate([quads[:,[i,(i+1)%4]] for i in range(4)])
edges = np.unique(np.sort(edges,axis=1),axis=0)
# Adjacent triangles in winding order allow normal reconstruction on the GPU.
fans = [[] for _ in range(n)]
for a,b,c in triangles:
    fans[a].append((b,c))
    fans[b].append((c,a))
    fans[c].append((a,b))
offsets = np.cumsum([0]+list(map(len,fans)))
pairs = np.array([pair for group in fans for pair in group])
skin = head.skinning_weights
joints = np.column_stack([skin[1] + skin[2] + skin[3],skin[2],skin[3],np.zeros(n)])
OUT.mkdir(parents=True,exist_ok=True)
blob = bytearray()
blocks = {}
def block(key, arr, dtype):
    blob.extend(bytes(-len(blob) % 16))
    data = np.ascontiguousarray(arr, dtype=dtype).tobytes()
    blocks[key] = [len(blob),len(data)]
    blob.extend(data)

block('base',np.column_stack([base,ao]),'<f4')
block('joints',joints,'<f2')
block('triangles',triangles,'<u2')
block('edges',edges,'<u2')
block('offsets',offsets,'<u4')
block('pairs',pairs,'<u2')
block('morphs',np.pad(np.array(morphs + list(edits[:25])),((0,0),(0,0),(0,1))),'<f2')
(OUT/'LiveRig.bin').write_bytes(blob)
(OUT/'LiveRig.json').write_text(json.dumps(dict(count=n, tracking=list(channels),
    sliders=schema['channels'][:25],blocks=blocks),indent=2)+'\n')
shutil.copy(ROOT/'public/GNM-LICENSE.txt', OUT/'GNM-LICENSE.txt')
print(n, 'vertices,',len(channels),'live channels,', len(blob), 'bytes')
