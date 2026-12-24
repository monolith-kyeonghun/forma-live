"""End-to-end tests with Google GNM's four synthetic sample portraits."""
from io import BytesIO
from pathlib import Path
import unittest

import numpy as np
from fastapi import HTTPException
from PIL import Image

import server

SAMPLES = server.ROOT / ".local/GNM/gnm/prediction/fitter/sample_data/single_image"


class FaceTests(unittest.TestCase):
    def test_invalid_input(self):
        with self.assertRaises(HTTPException) as error:
            server.predict(b"invalid")
        self.assertEqual(error.exception.status_code, 400)
        empty = BytesIO()
        Image.new('RGB', (512, 512), 'gray').save(empty, "PNG")
        with self.assertRaises(HTTPException) as error:
            server.predict(empty.getvalue())
        self.assertEqual(error.exception.status_code, 422)

    def test_photo_geometry(self):
        samples = sorted(SAMPLES.glob('*.jpg'))
        self.assertEqual(len(samples), 4)
        faces = []
        floats = 17821 * 3
        for path in samples:
            with self.subTest(photo=path.name):
                data = server.predict(path.read_bytes())
                fields = np.frombuffer(data, dtype='<f4', count=3*floats + 3)
                neutral, expression, uv = fields[:-3].reshape(3, 17821, 3)
                self.assertTrue(np.isfinite(fields).all())
                self.assertTrue(240 < np.ptp(neutral[:, 1]) < 410)
                self.assertGreater(np.linalg.norm(expression,axis=1).max(), 1)
                self.assertTrue(np.all((uv >= 0) & (uv <= 1)))
                self.assertGreater(np.count_nonzero(uv[:, 2] > .9), 500)
                self.assertTrue(np.all((fields[-3:] >= 0) & (fields[-3:] <= 1)))
                for previous in faces:
                    self.assertGreater(np.abs(previous - neutral).mean(), 1)
                faces.append(neutral)
                with Image.open(BytesIO(data[fields.nbytes:])) as image:
                    self.assertEqual(image.format, 'JPEG')
                    self.assertFalse(image.getexif())
                    image.verify()


if __name__ == '__main__':
    unittest.main()
