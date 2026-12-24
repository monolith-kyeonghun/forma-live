# Forma Live

**[실시간 카메라 바로 실행](https://monolith-kyeonghun.github.io/forma-live/)**

웹과 iPhone 앱에서 내 얼굴형을 추정한 3D 모델이 표정과 고개 움직임을 따라 합니다. 사진을 불러와 얼굴의 각 부위를 편집하고 3D 파일로 저장할 때는 Mac용 편집기를 사용하세요.

## 웹에서 사용하기

1. iPhone Safari 또는 데스크톱 브라우저에서 링크를 열고 **카메라 시작**을 누르세요. 카메라 접근을 허용하면 필요한 모델을 내려받습니다.
2. 밝은 곳에서 편안한 표정으로 정면을 보세요. **실시간**은 표정 추적 상태입니다. **GNM Head**가 **내 얼굴 맞춤**으로 바뀌면 눈·코·입과 턱선의 비율이 적용된 상태입니다.
3. 더 닮게 만들려면 **정밀 맞춤 → 맞춤 시작**을 누르세요. 정면에서 눈을 뜨고 입을 편하게 다문 후 안내에 따라 한쪽으로 약 25°, 다음으로 반대쪽으로 약 25° 고개를 돌리세요. **정밀 맞춤 · 3방향**이 표시되면 완료입니다. 정면만 적용하려면 첫 단계 후 **여기까지**를 누르세요.
4. **얼굴색**으로 정면에서 얻은 피부색, 눈썹, 입술 등을 표시하거나 석고로 돌아갈 수 있습니다. 안경이나 머리카락이 얼굴을 가리면 해당 부분도 표면에 보일 수 있습니다. **더 보기 → 기본 맞춤 다시 하기**로 정밀 결과를 지울 수 있습니다.
5. **표정 강도**를 0~150%로 조절하세요. 0%에서는 맞춘 얼굴형을 유지한 채 무표정이 됩니다. 숫자를 누르면 100%로 돌아갑니다.
6. **표정 고정**으로 카메라를 끈 뒤에도 표정 강도나 시점을 바꿀 수 있습니다. **종료** 또는 **초기화**를 누르면 맞춘 얼굴을 지웁니다.
7. 오른쪽 위 **더 보기**에서 내 얼굴 맞춤, 고개 움직임, 미리보기를 각각 끄고 켤 수 있습니다. 화면을 두 번 누르면 현재 방향을 정면으로 맞춥니다.

카메라 영상과 얼굴 데이터는 기기 안에서만 처리하며 저장하거나 전송하지 않습니다. 실시간 추적 중에 다른 탭으로 이동하면 카메라가 꺼집니다. 앱 내부 브라우저에서 카메라가 열리지 않으면 링크를 Safari에서 직접 여세요.

기본 맞춤은 [MediaPipe Face Landmarker](https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker/web_js)로 얻은 68개 특징점에 GNM Head의 얼굴형 기저 80개를 맞춥니다. 세 프레임에서 표정의 영향을 보정한 뒤 결과를 평균 내고, 실시간 표정에는 GNM OpenXR 데이터를 사용합니다. 단일 카메라 영상에서 추정한 형태여서 iPhone 앱의 ARKit 측정 결과와 다를 수 있습니다. 기본 맞춤은 피부 무늬를 재현하지 않습니다.

정밀 맞춤은 선택한 경우에만 [Google GLR Head Small v4](https://huggingface.co/google/glr-v4)와 [LiteRT.js](https://github.com/google-ai-edge/LiteRT/tree/main/litert/js)를 추가로 내려받습니다. 처음 받는 용량은 약 45MB입니다. 729개 출력 중 GNM 외부 피부에 해당하는 525개 점을 후보로 삼아 신뢰도가 낮은 점의 영향을 줄입니다. 각 방향의 카메라 자세와 표정을 분리한 뒤 하나의 얼굴형을 추정합니다. 얼굴색은 정면 프레임 한 장을 얼굴 앞면에 입혀 표현합니다. 실제 깊이 센서를 쓰지 않으며 옆얼굴, 머리카락과 가려진 부분은 그대로 재현하기 어렵습니다. 정밀 맞춤을 생략해도 표정 추적을 사용할 수 있습니다.

## 다운로드

[최신 GitHub 릴리스](https://github.com/monolith-kyeonghun/forma-live/releases/latest)에서 사용 환경에 맞는 ZIP 파일을 받으세요.

| 파일 | 사용 방법 |
|---|---|
| `Forma-Mac` | 압축을 풀고 `Forma.command`를 실행합니다. Git, curl, uv가 필요하며 첫 실행 때 모델 약 1.96GB를 받습니다. 화면은 미리 빌드돼 있어 Node.js가 필요 없습니다. |
| `FormaLive-iOS` | Mac에서 Xcode 프로젝트를 열고 Signing & Capabilities에서 팀을 선택한 뒤 실제 iPhone에 빌드합니다. |
| `FormaLive-Simulator-arm64` | Apple Silicon Mac의 iOS 시뮬레이터에 압축을 푼 .app을 드래그합니다. 카메라 없이 표정 체험을 할 수 있습니다. |

![Forma 3D 얼굴 편집 화면](docs/editor.png)

## iPhone에서 실시간으로 따라 하기

[Forma Live](ios/README.md)는 전면 카메라로 표정과 머리 움직임을 추적하는 iPhone 앱입니다. Mac에서 편집한 얼굴을 가져가려면 **내보내기 → iPhone용 얼굴**을 선택해 .forma 파일을 iPhone에서 여세요.

## Mac에서 열기

[Forma.command](Forma.command)를 Finder에서 더블클릭하면 서버가 시작되고 [편집기](http://127.0.0.1:8765)가 열립니다. 실행 중에는 터미널 창을 열어 두세요. 종료하려면 터미널에서 Control+C를 누르세요. 이미 실행 중이라면 브라우저에서 위 링크로 바로 접속할 수 있습니다.

1. **사진 업로드**를 누르거나 사진을 끌어 놓으세요. 사진이 없다면 왼쪽 위 **기본 모델 → 예시 사진으로 체험**을 누르세요.
2. **얼굴형, 눈, 코, 입, 표정** 탭에서 슬라이더나 숫자를 조절하세요. 처음에는 무표정으로 표시합니다. **표정 → 사진 속 표정**을 100으로 올리면 입력 사진에서 추정한 표정이 적용됩니다.
3. **솔리드**에서 형태를 확인하고 **사진**에서 사진을 얼굴 앞면에 투영해 보세요. **와이어프레임**에서 곡면 구조를 확인할 수 있습니다.
4. **내보내기**에서 GLB, iPhone용 얼굴 또는 PNG를 선택하세요. GLB에는 현재 보는 형상의 정적 메시와 재질이 들어갑니다. 사진과 리깅, 슬라이더 설정은 포함하지 않습니다. PNG는 모델만 투명 배경에 저장하며 사진 모드도 반영합니다.

| 조작 | 기능 |
|---|---|
| 드래그 / 우클릭 드래그 | 회전 / 이동 |
| 마우스 휠 / 두 손가락 | 확대·축소 |
| 모델 화면 더블클릭 | 기본 시점 복원 |
| 슬라이더 더블클릭 | 해당 수치 초기화 |
| Space 누르고 있기 | 편집 전 모델 보기 |
| ⌘Z / ⇧⌘Z | 실행 취소 / 다시 실행 |

새 모델을 열거나 새로고침하면 현재 작업이 초기화되므로 먼저 내보내세요. 입력 사진은 이 컴퓨터의 메모리에서 처리합니다. 서버는 127.0.0.1에서만 실행되며 업로드 파일을 디스크에 저장하지 않습니다. 모델을 설치한 뒤에는 인터넷 없이 실행할 수 있습니다.

## 사진 선택과 한계

- 한 사람의 얼굴이 밝고 선명하게 나온 정면 사진을 권장합니다. 25MB, 5,500만 화소 이하의 JPG, PNG, WebP, HEIC, AVIF를 받습니다.
- 한 장에서 깊이와 가려진 부분을 추정하므로 실측용 3D 스캔과 차이가 있습니다. 머리카락과 액세서리는 모델링하지 않습니다. 사진 모드에서 옆면, 눈꺼풀과 입 안은 원본 각도와 표정에 따라 어색할 수 있습니다.
- 여러 변형을 극단적인 값으로 동시에 적용하면 메시가 겹칠 수 있습니다.

## 웹 개발과 배포

Node.js 24와 npm을 사용합니다. 웹 빌드에는 Python이나 별도의 추론 서버가 필요 없습니다.

```sh
npm ci
npm run build:web
python3 -m http.server 4173 --bind 127.0.0.1 --directory dist-web
# 다른 터미널에서 Chrome으로 합성 카메라 입력과 표정 강도를 검사합니다.
FORMA_URL=http://127.0.0.1:4173/ npm run test:web
```

웹 관련 파일을 main 브랜치에 푸시하면 [GitHub Actions](.github/workflows/pages.yml)에서 dist-web을 빌드해 GitHub Pages에 배포합니다. 모델 파일을 다시 생성하려면 Mac용 설치 후 `.venv/bin/python scripts/web_rig.py`와 `.venv/bin/python scripts/dense_rig.py`를 실행하세요. [MediaPipe 모델](https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task)과 [런타임](public/MediaPipe-LICENSE.txt)은 사이트와 함께 제공합니다.

## Mac 설치와 개발

Apple Silicon Mac, Python 3.13, Node.js 24, Chrome에서 확인했습니다. 새 환경에서 설치할 때는 Git, curl, uv, Node.js와 npm이 필요합니다. 프로젝트 폴더에서 아래 명령을 실행하세요.

```sh
bash scripts/run.sh
```

첫 실행은 가상 환경을 만들고 Google의 공개 모델 약 1.96GB와 고정 버전의 코드를 .local에 받아 검증합니다. 설치 파일을 다시 확인하려면 `.venv/bin/python scripts/setup.py`를 실행하세요. 소스 편집 중에는 서버를 켜 둔 상태로 별도의 터미널에서 `npm run dev`를 실행할 수 있습니다.

```sh
npm run build
.venv/bin/python -m unittest discover tests
# 편집기 서버와 Chrome이 필요합니다.
npm test
```

기본 메시와 조절 데이터는 public/head.bin에 포함되어 있습니다. 다시 생성하려면 `uv pip install embreex==4.4.0.post1` 설치 후 `.venv/bin/python scripts/prepare.py`와 `npm run build`를 실행하세요.

## 구현과 출처

- 웹의 정밀 맞춤에 포함된 glr-head-v4.tflite는 Google GLR v4의 glr_head_small 원본이며 dense.json은 같은 모델의 메타데이터와 GNM Head에서 파생한 정점 번호를 담습니다. Google GLR, GNM, LiteRT.js에는 [Apache 2.0](public/GNM-LICENSE.txt)이 적용됩니다.

- [Google GNM](https://github.com/google/GNM/tree/69a73d4e70c0daacdb2af9e71cc8e52260868781)과 [GNM Prediction](https://google.github.io/GNM/prediction/)을 사용합니다. [GLR](https://huggingface.co/google/glr-v4)로 얼굴을 검출하고 [GMR](https://huggingface.co/google/gmr-v4)로 [GNM Head v4](https://huggingface.co/google/gnm-v4) 계수를 추정합니다. fitting.py에서 보이는 피부의 기준점을 사진에 다시 투영하여 위치 오차를 줄입니다.
- public/head.bin은 GNM Head에서 투명한 각막 표면을 제외하고 음영과 편집용 변위를 추가한 파생 데이터입니다. 형태 슬라이더 25개는 앱에서 정의한 국소 변형이며 표정 6개는 GNM 표정 기저에서 계산했습니다. 사진을 올리면 추정한 원본 표정 조절 항목이 추가됩니다.
- public/example.jpg는 [Google LLC, GNM Team의 합성 예시 사진](https://github.com/google/GNM/tree/69a73d4e70c0daacdb2af9e71cc8e52260868781/gnm/prediction/fitter/sample_data)입니다. GNM 코드, 데이터, 예시 사진에 [Apache 2.0](public/GNM-LICENSE.txt)이 적용됩니다.
- 화면에는 [Three.js](public/Three-LICENSE.txt), [Lucide](public/Lucide-LICENSE.txt), [Pretendard](public/Pretendard-LICENSE.txt)를 사용했습니다.
