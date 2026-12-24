"""Forma's loopback-only photo to GNM Head service. No photo persistence."""
import io
import cv2
import logging
import os
import sys
import threading
from functools import cache
from pathlib import Path

import numpy as np
from fastapi import FastAPI, HTTPException, Request
from fastapi.staticfiles import StaticFiles
from PIL import Image, ImageOps
from pillow_heif import register_heif_opener
from starlette.concurrency import run_in_threadpool
from starlette.middleware.gzip import GZipMiddleware
from starlette.middleware.trustedhost import TrustedHostMiddleware
from starlette.responses import Response

ROOT = Path(__file__).resolve().parent
MODELS = ROOT / ".local/models"
sys.path.insert(0, str(ROOT / ".local/GNM"))
from gnm.prediction.predictors import gmr, landmarks
from gnm.prediction.predictors.backends.tflite import TFLiteOptions
from gnm.prediction.predictors.core import camera
from gnm.prediction.predictors.detectors import iterative_detector
from gnm.shape import gnm_numpy
from fitting import refine, projection

register_heif_opener()
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(GZipMiddleware, minimum_size=4096, compresslevel=4)
app.add_middleware(TrustedHostMiddleware, allowed_hosts=["localhost", "127.0.0.1", "testserver"])
MAX_BYTES = 25 * 1024 * 1024
options = TFLiteOptions(num_threads=min(os.cpu_count() or 4, 6))
inference_lock = threading.Lock()


@cache
def detector():
    lm = landmarks.LandmarkModel.from_custom_dir(MODELS / "glr", backend_options=options)
    return iterative_detector.IterativeDetector(model=lm)


@cache
def reconstruction():
    prediction = gmr.GMRModel.from_custom_dir(
        MODELS / "gmr", signature="inference_with_camera_to_image", backend_options=options
    )
    head = gnm_numpy.GNM.from_custom_file(MODELS / "gnm_head.npz")
    return prediction, head


def decode(content):
    try:
        with Image.open(io.BytesIO(content), formats=("JPEG", "PNG", "WEBP", "HEIF", "AVIF")) as source:
            if source.width * source.height > 55_000_000:
                raise HTTPException(413, "사진 해상도가 너무 높습니다. 5,500만 화소 이하로 줄여 주세요.")
            source.draft("RGB", (2048, 2048))
            source.thumbnail((2048, 2048), Image.Resampling.LANCZOS)
            return np.asarray(ImageOps.exif_transpose(source).convert("RGB"))
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError) as exc:
        raise HTTPException(400, "사진을 읽을 수 없습니다. JPG, PNG, WebP 또는 HEIC 사진을 선택해 주세요.") from exc


def predict(content):
    with inference_lock:
        image = decode(content)
        height, width = image.shape[:2]
        boxes = detector().predict_from_image(image)
        if not boxes or boxes[0].confidence < .955 or min(boxes[0].size) < 42:
            raise HTTPException(422, "얼굴을 찾지 못했습니다. 한 사람의 얼굴이 크게 나온 밝은 정면 사진을 사용해 주세요.")
        model, head = reconstruction()
        roi = model.roi_from_box(boxes[0])
        cam = camera.PinholeIntrinsics.from_image_sizes([(width, height)])
        fit = model.predict_from_rois([image], [roi], camera_to_image=cam.crop([roi]))
        # Discard camera pose so the 3D view starts centered. Keep the
        # expression as a separate target that can be blended back in.
        lm = detector().model
        observation = lm.predict_from_image(image, roi=lm.roi_from_box(boxes[0]))
        try:
            identity, expression, rotation, translation = refine(
                head, np.asarray(lm.decoder.metadata.landmark_indices), fit.identity[0],
                fit.expression[0], cam.camera_to_image[0], observation.image_coordinates[0],
                observation.image_sigmas[0]
            )
        except (cv2.error, ValueError, np.linalg.LinAlgError) as exc:
            raise HTTPException(422, "얼굴 위치를 맞추지 못했습니다. 밝은 정면 사진으로 다시 시도해 주세요.") from exc
        rest = head(identity=identity)
        posed = head(identity=identity, expression=expression)
        uv, rgb = projection(head, posed, rotation, translation, cam.camera_to_image[0], image)
        result = np.stack([rest * 1000, (posed - rest) * 1000, uv])
        if not np.isfinite(result).all() or np.max(np.abs(result)) > 1000:
            raise HTTPException(422, "얼굴 형태를 추정하기 어렵습니다. 다른 사진으로 시도해 주세요.")
        preview = Image.fromarray(image)
        preview.thumbnail((1350, 1350))
        thumbnail = io.BytesIO()
        preview.save(thumbnail, format="JPEG", quality=93)
        return result.astype("<f4").tobytes() + rgb.astype("<f4").tobytes() + thumbnail.getvalue()


@app.get("/api/health")
def health():
    return {"service": "forma-gnm", "version": 4}


@app.post("/api/face")
async def face(request: Request):
    if request.headers.get("sec-fetch-site") == "cross-site":
        raise HTTPException(403, "외부 사이트 요청은 지원하지 않습니다.")
    body = bytearray()
    async for chunk in request.stream():
        if len(chunk) + len(body) > MAX_BYTES:
            raise HTTPException(413, "25MB 이하의 사진을 선택해 주세요.")
        body.extend(chunk)
    try:
        data = await run_in_threadpool(predict, body)
    except HTTPException:
        raise
    except Exception as exc:
        logging.exception("Local GNM processing failed")
        raise HTTPException(500, "모델을 실행하지 못했습니다. 실행 창의 오류를 확인해 주세요.") from exc
    return Response(data, media_type="application/octet-stream", headers={"Cache-Control": "no-store"})


if (ROOT / "dist").is_dir():
    app.mount("/", StaticFiles(directory=ROOT / "dist", html=True))
