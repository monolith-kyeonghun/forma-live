"""Refine the GMR estimate against visible GLR landmarks in the input camera."""

import cv2
import numpy as np
from scipy.linalg import solve

# GNM Head v4 component ranges. Leave eyeball and dental parameters separate.
FACE = 170
EXP = np.r_[0:35, 100:135, 200:263]


def refine(head, indices, identity, expression, intrinsics, pixels, sigma):
    # Use skin on the rigid head. Neck, tongue, teeth, and eye globes can
    # articulate independently and would bias a single rigid fit.
    exterior = head.vertex_groups[head.vertex_group_names.index('skin_exterior')]
    select = (exterior[indices] > 0) & (head.skinning_weights[1, indices] > .85)
    select &= np.isfinite(pixels).all(axis=1) & np.isfinite(sigma).all(axis=1)
    if np.count_nonzero(select) < 60:
        raise ValueError("Insufficient landmarks")
    rows = indices[select]
    target = pixels[select].astype(float)
    cam = intrinsics.astype(float)
    # Very large residual coefficients can produce visible creases at the
    # ears and neck. Limit the influence of uncertain feed-forward predictions.
    identity = identity.copy()
    expression = expression.copy()
    identity[:FACE] *= min(1., 1.5 / max(.01, identity[:FACE].std()))
    identity[FACE:] = identity[FACE:].clip(-3, 3)
    expression *= min(1., 1.6 / max(.01, expression.std()))
    prior = np.r_[identity[:FACE], expression[EXP]].astype(float)
    prior *= .78
    identity[:FACE] = 0
    expression[EXP] = 0
    base = head(identity=identity, expression=expression)[rows].astype(float) * 1000
    basis = np.concatenate((head.vertex_identity_basis[:FACE, rows],
                            head.expression_basis[EXP[:,None], rows]))
    basis = np.ascontiguousarray(basis.transpose(1, 2, 0), dtype=float) * 1000
    weights = prior.copy()
    initial = base + basis @ weights
    good, rotation, translation = cv2.solvePnP(initial, target, cam, None, flags=cv2.SOLVEPNP_SQPNP)
    if not good or translation[2, 0] < 120:
        raise ValueError("Invalid camera pose")

    # Iteratively reweighted Gauss-Newton. Use the projection derivative
    # with respect to translation for the 3D position Jacobian as well.
    scale = max(1., np.ptp(target[:, 0]) / 190)
    error = np.maximum(sigma[select].mean(axis=1), scale * .85)
    for iteration in range(7):
        xyz = base + basis @ weights
        prediction, jac = cv2.projectPoints(xyz, rotation, translation, cam, None)
        residual = target - prediction[:, 0]
        robust = 1 / np.sqrt(1 + (residual**2).sum(axis=1) / (4 * error)**2)
        confidence = np.repeat(np.sqrt(robust) / error, 2)
        dxyz = jac[:, 3:6].reshape(-1, 2, 3) @ cv2.Rodrigues(rotation)[0]
        dparams = (dxyz @ basis).reshape(len(jac), -1)
        design = np.hstack((jac[:, :6], dparams)) * confidence[:, None]
        reg = 1.5 if iteration < 2 else 1.
        normal = design.T @ design
        normal[6:, 6:] += np.eye(len(prior)) * reg
        rhs = design.T @ (residual.flatten() * confidence)
        rhs[6:] += (prior - weights) * reg
        step = solve(normal, rhs, assume_a='pos')
        rotation[:, 0] += step[:3]
        translation[:, 0] += step[3:6]
        weights += step[6:]
        if np.linalg.norm(step) < .015:
            break
    if np.median(np.linalg.norm(residual, axis=1)) > 10 * scale or not np.all(np.isfinite(weights)):
        raise ValueError("Landmark reprojection failed")
    identity[:FACE] = weights[:FACE]
    expression[EXP] = weights[FACE:]
    return identity, expression, rotation, translation


def projection(head, posed, rotation, translation, intrinsics, image):
    """Return u, v and a feathered visibility mask for the optional photo view."""
    height, width = image.shape[:2]
    projected = cv2.projectPoints(posed.astype(float) * 1000, rotation, translation,
                                  intrinsics.astype(float), None)[0][:, 0]
    uv = projected / (width, height)
    # Fade out before hair, ears, neck, and occluded sides of the face.
    # The head's rest geometry provides a stable mask for any expression.
    x, y, z = head.template_vertex_positions.T * 1000
    normals = head.compute_vertex_normals(posed)
    facing = -normals @ cv2.Rodrigues(rotation)[0][2]
    region = np.minimum.reduce([(y - 182) / 16, (360 - y - .007 * x**2) / 31, (z - 63) / 43,
                                (71 - np.abs(x)) / 23, (facing + .16) / .44])
    center = (z > 106) & (y > 205) & (y < 322) & (np.abs(x) < 42)
    region[center] = 1.
    for group in ('eyes', 'upper_lip', 'lower_lip'):
        region[head.vertex_groups[head.vertex_group_names.index(group)] > 0] = 1.
    visible = np.minimum(uv, 1 - uv).min(axis=1) * 22
    mask = np.clip(np.minimum(region, visible), 0., 1.)
    cheek = (np.abs(x) > 23) & (np.abs(x) < 48) & (y > 249) & (y < 288)
    samples = projected[cheek & (mask > .7)].astype(int)
    if len(samples):
        rgb = np.median(image[samples[:, 1], samples[:, 0]], axis=0) / 255.
    else:
        rgb = np.array([.7, .54, .46])
    projection_uv = np.column_stack((np.clip(uv, 0., 1.), mask * mask * (3 - 2 * mask)))
    return projection_uv, rgb
