"""Build the small, editable browser mesh from Google's GNM Head v4."""
import json
import sys
from pathlib import Path

import numpy as np
from embreex.mesh_construction import TriangleMesh
from embreex.rtcore_scene import EmbreeScene

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".local/GNM"))
from gnm.shape import gnm_numpy, gnm_landmarks

head = gnm_numpy.GNM.from_custom_file(ROOT / ".local/models/gnm_head.npz")
vertices = head.template_vertex_positions * 1000
x, y, z = vertices.T
a = np.abs(x)
side = np.sign(x)


def group(name):
    return head.vertex_groups[head.vertex_group_names.index(name)] > 0


def smooth(val, low, high):
    t = np.clip((val - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)


def falloff(*axes):
    return np.exp(-sum(((v - center) / radius) ** 2 for v, center, radius in axes))


def field(dx=0, dy=0, dz=0):
    return np.column_stack(np.broadcast_arrays(dx, dy, dz, x)[:3])


def shape_controls():
    # The vertex correspondence is identical on every GNM v4 head. Deform
    # local regions in template space, including sockets and mouth interior.
    face = smooth(y, 135, 215)
    jaw = falloff((y, 218, 38), (z, 61, 57)) * smooth(a, 12, 57)
    chin = falloff((y, 190, 27), (a, 0, 42), (z, 120, 40))
    cheek = falloff((a, 47, 23), (y, 249, 31), (z, 99, 29))
    temple = falloff((a, 61, 23), (y, 276, 29), (z, 82, 47))
    eye = smooth(a, 4, 18) * smooth(a, 62, 44) * smooth(z, 68, 98)
    eye *= smooth(abs(y - 302), 29, 10)
    eye[group('eyes')] = 1
    canthus = falloff((a, 44, 11), (y, 301, 13), (z, 108, 15))
    brow = falloff((a, 32, 30), (y, 322, 12), (z, 117, 26))
    nose = falloff((a, 0, 21), (y, 268, 26), (z, 138, 25))
    nostril = falloff((a, 16, 11), (y, 260, 11), (z, 126, 16)) * smooth(a, 0, 12)
    tip = falloff((a, 0, 13), (y, 266, 13), (z, 145, 19))
    bridge = falloff((a, 0, 13), (y, 287, 21), (z, 134, 19))
    mouth = smooth(a, 54, 23) * smooth(abs(y - 232), 28, 8) * smooth(z, 97, 121)
    lip = falloff((a, 0, 24), (y, 232, 14), (z, 133, 13))
    corner = falloff((a, 25, 14), (y, 231, 13), (z, 120, 18))
    return {
        'width': field(dx=x * .16 * face),
        'length': field(dy=(y - 292) * .13 * face),
        'forehead': field(dy=17 * smooth(y, 318, 405)),
        'cheekbone': field(dx=side * 9 * temple, dz=4 * temple),
        'cheek': field(dx=side * 5 * cheek, dz=8 * cheek),
        'jaw': field(dx=side * 12 * jaw),
        'chin': field(dy=-12 * chin, dz=3 * chin),
        'eyeSize': field(dx=(x - side * 31) * .22 * eye, dy=(y - 302) * .30 * eye),
        'eyeDistance': field(dx=side * 6 * eye),
        'eyeHeight': field(dy=6 * eye),
        'eyeTilt': field(dy=5 * canthus),
        'eyeDepth': field(dz=4.5 * eye),
        'browBone': field(dz=5.5 * brow),
        'noseLength': field(dy=-7.5 * nose),
        'noseWidth': field(dx=x * .34 * nose),
        'noseHeight': field(dz=9 * nose),
        'bridge': field(dz=6 * bridge),
        'tip': field(dy=5 * tip, dz=1.5 * tip),
        'nostrils': field(dx=side * 4.5 * nostril),
        'mouthWidth': field(dx=x * .28 * mouth),
        'mouthHeight': field(dy=6 * mouth),
        'upperLip': field(dy=4.2 * lip * smooth(y, 232, 240)),
        'lowerLip': field(dy=-4.5 * lip * smooth(y, 231, 223)),
        'lipDepth': field(dz=6 * lip),
        'corners': field(dy=5 * corner),
    }


def expressions():
    # Solve for GNM expression coefficients using the official sparse-68
    # landmarks as handles. Regularization damps poorly observed modes.
    lm = gnm_landmarks.load_landmarks(gnm_landmarks.GNMLandmarksType.HEAD_SPARSE_68)
    basis = head.expression_basis * 1000
    disp = np.einsum('elvc,lv->lce', basis[:, lm.indices], lm.weights)
    A = disp.reshape(-1, len(basis)).astype(np.float64)
    inverse = np.linalg.solve(A.T @ A + .45 * np.eye(len(basis)), A.T)
    mirror = head.mirror_indices

    def solve(*constraints):
        target = np.zeros((68, 3))
        for indices, move in constraints:
            target[indices] = move
        coef = inverse @ target.flatten()
        motion = np.einsum('e,evc->vc', coef, basis)
        return (motion + motion[mirror] * [-1, 1, 1]) / 2

    corners = [48, 54, 60, 64]
    return {
        'smile': solve((corners, [[-6, 8, -4], [6, 8, -4]] * 2),
                       ([49, 53, 55, 59, 61, 63, 65, 67], [0, 4, -1]),
                       ([50, 51, 52, 62], [0, 2, 0])),
        'jawOpen': solve((list(range(6, 11)), [0, -19, -7]),
                         ([56, 57, 58, 65, 66, 67], [0, -17, -6]),
                         ([55, 59], [0, -12, -5]), (corners, [0, -5, -2])),
        'pout': solve((corners, [[6, 0, 7], [-6, 0, 7]] * 2),
                      ([50, 51, 52, 56, 57, 58, 61, 62, 63, 65, 66, 67], [0, 0, 7])),
        'brows': solve((list(range(17, 27)), [0, 8, 0])),
        'squint': solve(([37, 38, 43, 44], [0, -3.1, 0]),
                        ([40, 41, 46, 47], [0, 2, 0])),
        'frown': solve(([20, 21], [3, -4, 1]), ([22, 23], [-3, -4, 1]),
                       ([19, 24], [0, -3, 0])),
    }


def occlusion(points, quads):
    triangles = np.concatenate((quads[:, [0, 1, 2]], quads[:, [0, 2, 3]]))
    scene = EmbreeScene()
    mesh = TriangleMesh(scene, points.astype('f'), triangles.astype('i'))
    normals = gnm_numpy.compute_vertex_normals(points, triangles)
    origin = (points + .08 * normals).astype('f')
    tangent = np.cross(normals, [0., 1., 0.])
    tangent /= np.maximum(1e-8, np.linalg.norm(tangent, axis=1, keepdims=True))
    bitangent = np.cross(normals, tangent)
    samples = 384
    occ = np.zeros(len(points))
    for i in range(samples):
        phi = 2.39996323 * i
        r = np.sqrt((i + .5) / samples)
        direction = (tangent * np.cos(phi) + bitangent * np.sin(phi)) * r + normals * np.sqrt(1 - r*r)
        dist = scene.run(origin, direction.astype('f'), query='DISTANCE')
        occ += np.exp(-dist / 34)
    light = np.clip(1 - occ / samples, .065, 1)
    light[group('teeth')] = .58
    return light


if __name__ == '__main__':
    # Keep the iris and pupil geometry. The outer transparent cornea is
    # excluded from the opaque clay surface and its occlusion pass.
    quads = head.quads[~group('eye_exteriors')[head.quads].any(axis=1)]
    controls = {**shape_controls(), **expressions()}
    ao = occlusion(vertices, quads)
    iris = np.where(group('pupils'), .25, np.where(group('irises'), .54, 1))
    with (ROOT / 'public/head.bin').open('wb') as out:
        vertices.astype('<f4').tofile(out)
        quads.astype('<u2').tofile(out)
        np.round(ao * iris * 255).astype('u1').tofile(out)
        for name, offset in controls.items():
            # Store in 1/32 mm steps, decoded once on the client.
            np.rint(offset * 32).astype('<i2').tofile(out)
    schema = dict(points=len(vertices), quads=len(quads), channels=list(controls))
    (ROOT / 'src/mesh.json').write_text(json.dumps(schema, indent=2) + '\n')
