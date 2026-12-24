type Channel = [string, string, number?]
export const categories: { label: string; icon: string; controls: Channel[] }[] = [
  {
    label: '얼굴형',
    icon: '<path d="M5 12C5 5 9 2.8 15 2.8S25 5 25 12l-1 7c-.5 2.6-5.8 8.2-8.2 8.2h-1.6C11.8 27.2 6.5 21.6 6 19z"/><path stroke-dasharray="1.5 3" d="M15 5v20M7 14h16"/>',
    controls: [
      ['width', '얼굴 너비'],
      ['length', '얼굴 길이'],
      ['forehead', '이마 높이'],
      ['cheekbone', '광대 너비'],
      ['cheek', '볼 볼륨'],
      ['jaw', '턱 너비'],
      ['chin', '턱 길이'],
    ],
  },
  {
    label: '눈',
    icon: '<path d="M2 15s4.5-7.8 13-7.8S28 15 28 15s-4.5 7.8-13 7.8S2 15 2 15Z"/><circle cx="15" cy="15" r="4.7"/><circle cx="15" cy="15" r="1.6" fill="currentColor" stroke="none"/>',
    controls: [
      ['eyeSize', '눈 크기'],
      ['eyeDistance', '눈 사이 간격'],
      ['eyeHeight', '눈 높이'],
      ['eyeTilt', '눈꼬리 각도'],
      ['eyeDepth', '눈 돌출 정도'],
      ['browBone', '눈썹뼈 높이'],
    ],
  },
  {
    label: '코',
    icon: '<path d="M13 3c0 6 0 9-2.5 12S6 21.5 12 22m0 0c2 0 2.1 2.4 4.3 2.4 2.1 0 2.3-2.4 4.8-2.4 3.5 0 5.6-3.9 2.1-6.9M18 22.9c0-1.4 1.1-2.2 2.8-2.2"/>',
    controls: [
      ['noseLength', '코 길이'],
      ['noseWidth', '코 너비'],
      ['noseHeight', '코 높이'],
      ['bridge', '콧대 높이'],
      ['tip', '코끝 각도'],
      ['nostrils', '콧볼 너비'],
    ],
  },
  {
    label: '입',
    icon: '<path d="M1.8 14.7C6 13.2 9.3 8 12 8c1 0 2.2 1.3 3 1.3S17 8 18 8c2.7 0 6 5.2 10.2 6.7C24 21 20.5 22.5 15 22.5S6 21 1.8 14.7Z"/><path d="M2 14.7c7 .3 9-1.6 13 0 4-1.6 6 .3 13 0"/>',
    controls: [
      ['mouthWidth', '입 너비'],
      ['mouthHeight', '입 위치'],
      ['upperLip', '윗입술 두께'],
      ['lowerLip', '아랫입술 두께'],
      ['lipDepth', '입술 돌출 정도'],
      ['corners', '입꼬리 높이'],
    ],
  },
  {
    label: '표정',
    icon: '<circle cx="15" cy="15" r="11.9"/><path d="M9.3 17.9a6.5 6.5 0 0 0 11.4 0"/><path stroke-width="2.6" d="M10.8 11.8v.6m8.4-.6v.6"/>',
    controls: [
      ['smile', '미소', 0],
      ['jawOpen', '입 벌리기', 0],
      ['pout', '입술 내밀기', 0],
      ['brows', '눈썹 높이'],
      ['squint', '눈 가늘게 뜨기', 0],
      ['frown', '미간 찌푸리기', 0],
    ],
  },
]

export function slider(name: string, label: string, min = -100) {
  return `<div class="param" data-name="${name}">
    <label for="${name}">${label}<input aria-label="${label} 수치" type="number" min="${min}" max="100" step="1" value="0"></label>
    <input id="${name}" type="range" aria-label="${label}" min="${min}" max="100" step="1" value="0" title="두 번 눌러 초기화">
  </div>`
}
