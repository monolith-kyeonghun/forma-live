import SwiftUI
import UniformTypeIdentifiers

private let accent = Color(red: 0.70, green: 0.63, blue: 1)
private let ink = Color(red: 0.09, green: 0.09, blue: 0.125)
private let muted = Color(red: 0.71, green: 0.71, blue: 0.78)
private let panel = Color(red: 0.115, green: 0.119, blue: 0.156)

@main struct FormaLiveApp: App {
  var body: some Scene {
    WindowGroup {
      Studio().preferredColorScheme(.dark).tint(accent)
    }
  }
}

struct FormaMark: View {
  var body: some View {
    Canvas { ctx, size in
      ctx.scaleBy(x: size.width / 36, y: size.height / 38)
      func piece(_ points: [CGPoint], _ color: Color) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        ctx.fill(path, with: .color(color))
      }
      piece(
        [.init(x: 2, y: 9), .init(x: 17, y: 1), .init(x: 34, y: 8), .init(x: 19, y: 17)], accent)
      piece([.init(x: 2, y: 9), .init(x: 17, y: 1), .init(x: 19, y: 17)], .white.opacity(0.55))
      piece(
        [.init(x: 2, y: 9), .init(x: 19, y: 17), .init(x: 10, y: 37), .init(x: 2, y: 32)],
        Color(red: 0.51, green: 0.4, blue: 0.93))
      piece(
        [.init(x: 10, y: 25), .init(x: 29, y: 15), .init(x: 29, y: 23), .init(x: 10, y: 33)], accent
      )
    }.frame(width: 29, height: 31)
  }
}

struct Studio: View {
  @StateObject private var tracker = Tracker()
  @Environment(\.scenePhase) private var phase
  @State private var editing = false
  @State private var styling = false
  @State private var showFile = false
  @State private var info = false
  @State private var explainScan = false
  @State private var dragStart: SIMD2<Float>?
  @State private var zoomStart: Float?
  @State private var resumeDemo = false
  private let shades = [
    Color(white: 0.88), Color(red: 0.68, green: 0.76, blue: 0.88),
    Color(red: 0.90, green: 0.63, blue: 0.46), accent,
  ]

  var body: some View {
    GeometryReader { proxy in
      VStack(spacing: 0) {
        header
        stage
        if styling {
          StylePanel(tracker: tracker) { withAnimation(.snappy) { styling = false } }
            .frame(height: min(306, proxy.size.height * 0.44))
        } else if editing {
          Adjustments(tracker: tracker)
            .frame(height: min(proxy.size.height * 0.44, 365))
        } else {
          controls
        }
      }
    }
    .background(ink.ignoresSafeArea())
    .onChange(of: phase) { _, next in
      if next == .background {
        resumeDemo = tracker.mode == .demo
        tracker.stop()
      } else if next == .active && resumeDemo {
        tracker.demo()
        resumeDemo = false
      }
    }
    .fileImporter(isPresented: $showFile, allowedContentTypes: [.formaFace]) { result in
      if case .success(let url) = result { tracker.load(url) }
    }
    .onOpenURL { url in if url.isFileURL { tracker.load(url) } }
    .alert(
      "Forma Live",
      isPresented: Binding(get: { tracker.error != nil }, set: { if !$0 { tracker.error = nil } })
    ) {
      if tracker.settingsNeeded {
        Button("설정 열기") {
          UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        }
      }
      Button("확인", role: .cancel) {}
    } message: {
      Text(tracker.error ?? "")
    }
    .sheet(isPresented: $info) { help }
    .sheet(isPresented: $explainScan) { scanGuide }

    #if targetEnvironment(simulator)
      .onAppear {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-Demo") { tracker.demo() }
        if args.contains("-ScanTest") { tracker.testScan() }
        if args.contains("-ScanGuide") { explainScan = true }
        if args.contains("-Wire") { tracker.wire = true }
        if args.contains("-Style") { styling = true }
        if args.contains("-Side") { tracker.orbit.x = 0.99 }
        if args.contains("-Edit") { editing = true }
      }
    #endif
  }

  private var status: (String, Color) {
    switch tracker.mode {
    case .idle: return ("대기 중", muted)
    case .requesting: return ("권한 확인", accent)
    case .searching: return ("얼굴 찾는 중", .orange)
    case .live: return ("실시간", Color.mint)
    case .frozen: return ("정지 화면", .yellow)
    case .demo: return ("표정 체험", accent)
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      FormaMark()
      Text("Forma").font(.system(size: 23, weight: .bold, design: .rounded)).tracking(-0.7)
      Text("LIVE").font(.system(size: 11, weight: .heavy)).tracking(1.2).foregroundStyle(accent)
      Spacer()
      HStack(spacing: 6) {
        Circle().fill(status.1).frame(width: 6, height: 6)
        Text(status.0).font(.system(size: 12, weight: .medium))
      }.padding(.horizontal, 11).frame(height: 28).background(.white.opacity(0.065), in: Capsule())
      Menu {
        Button {
          showFile = true
        } label: {
          Label("Forma 얼굴 가져오기", systemImage: "square.and.arrow.down")
        }
        Button {
          tracker.restore()
        } label: {
          Label("기본 얼굴로 돌아가기", systemImage: "person.crop.circle")
        }
        if tracker.surface != nil {
          Button {
            tracker.basicFit()
          } label: {
            Label("기본 맞춤 다시 하기", systemImage: "arrow.counterclockwise")
          }
        }
        Divider()
        Toggle("고개 움직임 반영", isOn: $tracker.followHead)
        Toggle("전면 카메라 미리보기", isOn: $tracker.showPreview)
        Divider()
        Button {
          info = true
        } label: {
          Label("사용 방법 및 정보", systemImage: "questionmark.circle")
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 38, height: 44).foregroundStyle(.white)
      }
      .accessibilityLabel("더 보기")
    }.padding(.leading, 18).padding(.trailing, 10).frame(height: 56)
  }

  private var stage: some View {
    ZStack {
      RadialGradient(
        colors: [
          Color(red: 0.28, green: 0.29, blue: 0.35), Color(red: 0.124, green: 0.128, blue: 0.17),
        ], center: .center, startRadius: 5, endRadius: 320)
      Canvas { ctx, size in
        for y in stride(from: 8.0, to: size.height, by: 19) {
          for x in stride(from: 8.0, to: size.width, by: 19) {
            ctx.fill(
              Path(ellipseIn: CGRect(x: x, y: y, width: 1.35, height: 1.35)),
              with: .color(.white.opacity(0.11)))
          }
        }
      }
      HeadView(tracker: tracker).contentShape(Rectangle())
        .gesture(
          DragGesture().onChanged { value in
            if dragStart == nil { dragStart = tracker.orbit }
            let start = dragStart ?? .zero
            tracker.orbit = SIMD2(
              start.x + Float(value.translation.width) * 0.008,
              max(-1.1, min(1.1, start.y + Float(value.translation.height) * 0.008)))
          }.onEnded { _ in dragStart = nil }
        )
        .simultaneousGesture(
          MagnifyGesture().onChanged { value in
            if zoomStart == nil { zoomStart = tracker.zoom }
            tracker.zoom = max(0.65, min(2.8, (zoomStart ?? 1) * Float(value.magnification)))
          }.onEnded { _ in zoomStart = nil }
        )
        .onTapGesture(count: 2) { tracker.center() }
      VStack(alignment: .leading) {
        HStack(alignment: .top) {
          if tracker.cameraOn && tracker.showPreview, let image = tracker.preview {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
              .frame(width: 78, height: 104).clipShape(RoundedRectangle(cornerRadius: 14))
              .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.28)))
              .accessibilityLabel("전면 카메라")
          }
          Spacer()
          VStack(spacing: 8) {
            tile("scope", "시점 및 정면 맞추기") { tracker.center() }
            tile(tracker.wire ? "circle.fill" : "globe", "표면 표시 전환") { tracker.wire.toggle() }
            if tracker.cameraOn {
              tile(tracker.showPreview ? "eye.slash" : "eye", "카메라 미리보기 전환") {
                tracker.showPreview.toggle()
              }
            }
          }
        }
        Spacer()
        if tracker.mode == .searching {
          Text("화면 중앙에 얼굴을 비춰 주세요").font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 16).padding(.vertical, 10).background(
              ink.opacity(0.92), in: Capsule()
            )
            .frame(maxWidth: .infinity)
        }
        if let hint = tracker.scanHint, tracker.mode == .live {
          HStack(spacing: 8) {
            Image(systemName: "viewfinder").foregroundStyle(accent)
            Text(hint).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
          }.padding(.horizontal, 16).padding(.vertical, 11)
            .background(ink.opacity(0.94), in: Capsule()).frame(maxWidth: .infinity)
        }
        if !tracker.scanning && !editing && !styling {
          HStack(spacing: 6) {
            Button {
              withAnimation(.snappy) { styling = true }
            } label: {
              Label("헤어·안경", systemImage: "eyeglasses").foregroundStyle(.white)
            }.accessibilityLabel("헤어와 안경 조절")
            if tracker.canColor {
              Button {
                tracker.showColor.toggle()
                tracker.wire = false
              } label: {
                Label("얼굴색", systemImage: "paintpalette")
                  .foregroundStyle(tracker.showColor && !tracker.wire ? accent : .white)
              }.accessibilityValue(tracker.showColor && !tracker.wire ? "켬" : "끔")
            }
            Spacer()
            if tracker.cameraOn && !tracker.customized {
              Button {
                explainScan = true
              } label: {
                Label(tracker.surface == nil ? "정밀 맞춤" : "다시 맞춤", systemImage: "viewfinder")
                  .foregroundStyle(accent)
              }
            }
          }.buttonStyle(ScanButton()).lineLimit(1).minimumScaleFactor(0.82)
        }
        if !tracker.scanning && !styling {
          HStack(spacing: 8) {
            ForEach(shades.indices, id: \.self) { i in
              Button {
                tracker.showColor = false
                tracker.color = i
                tracker.wire = false
              } label: {
                Circle().fill(
                  RadialGradient(
                    colors: [shades[i].opacity(1), shades[i], shades[i].opacity(0.4)],
                    center: .topLeading, startRadius: 4, endRadius: 29)
                )
                .frame(width: 21, height: 21).padding(4)
                .overlay(
                  Circle().stroke(
                    tracker.color == i && !tracker.wire && !tracker.showColor ? accent : .clear,
                    lineWidth: 1.5))
              }.accessibilityLabel(["석고", "실버 블루", "테라코타", "라벤더"][i])
            }
            Spacer()
            Button {
              withAnimation(.snappy) { editing.toggle() }
            } label: {
              Label(
                editing ? "완료" : "얼굴 편집", systemImage: editing ? "checkmark" : "slider.horizontal.3"
              )
              .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 13).frame(height: 36)
              .foregroundStyle(editing ? accent : .white)
              .background(ink.opacity(0.84), in: Capsule())
            }
          }
        }
      }.padding(16)
    }.clipped().frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func tile(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 17, weight: .medium))
        .foregroundStyle(.white).frame(width: 40, height: 40)
        .background(ink.opacity(0.72), in: Circle())
    }.accessibilityLabel(label)
  }

  private var controls: some View {
    VStack(spacing: 15) {
      HStack {
        Text(tracker.scanning ? "정밀 맞춤 중" : tracker.shapeName)
          .font(.system(size: 17, weight: .semibold))
        Spacer()
        Label("기기 내 처리", systemImage: "lock.fill").font(.system(size: 12)).foregroundStyle(muted)
      }
      HStack(spacing: 12) {
        Text("표정 강도").font(.system(size: 14, weight: .medium))
        Slider(value: $tracker.strength, in: 0...1.5, step: 0.01).accessibilityLabel("표정 강도")
        Text("\(Int((tracker.strength*100).rounded()))%").font(.system(size: 14, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(accent).frame(width: 48, alignment: .trailing)
      }
      HStack(spacing: 10) {
        if tracker.scanning {
          Button {
            tracker.endScan()
          } label: {
            Label(
              tracker.partial ? "여기까지" : "맞춤 취소",
              systemImage: tracker.partial ? "checkmark" : "xmark"
            )
            .frame(maxWidth: .infinity)
          }.buttonStyle(PadStyle(primary: true))
          Button {
            tracker.stop()
          } label: {
            Label("종료", systemImage: "stop.fill").padding(.horizontal, 21)
          }.buttonStyle(PadStyle(primary: false))
        } else if tracker.running {
          Button {
            tracker.stop(freeze: true)
          } label: {
            Label("표정 고정", systemImage: "pause.fill").frame(maxWidth: .infinity)
          }.buttonStyle(PadStyle(primary: true))
          Button {
            tracker.stop()
          } label: {
            Label("종료", systemImage: "stop.fill").padding(.horizontal, 21)
          }.buttonStyle(PadStyle(primary: false))
        } else {
          Button {
            if tracker.supported { tracker.start() } else { tracker.demo() }
          } label: {
            Label(
              tracker.supported ? "카메라 시작" : "표정 체험 시작",
              systemImage: tracker.supported ? "video.fill" : "play.fill"
            )
            .frame(maxWidth: .infinity)
          }.buttonStyle(PadStyle(primary: true)).disabled(tracker.mode == .requesting)
          Button {
            if tracker.mode == .frozen {
              tracker.stop()
            } else if tracker.supported {
              tracker.demo()
            } else {
              info = true
            }
          } label: {
            Label(
              tracker.mode == .frozen ? "초기화" : (tracker.supported ? "체험" : "도움말"),
              systemImage: tracker.mode == .frozen
                ? "arrow.counterclockwise"
                : (tracker.supported ? "play.fill" : "questionmark.circle")
            )
            .padding(.horizontal, 16)
          }.buttonStyle(PadStyle(primary: false))
        }
      }
    }.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
      .background(panel.ignoresSafeArea(edges: .bottom))
  }

  private var scanGuide: some View {
    NavigationStack {
      VStack(spacing: 18) {
        HStack(spacing: 18) {
          ForEach(["정면", "한쪽 25°", "반대쪽 25°"], id: \.self) { label in
            VStack(spacing: 10) {
              Image(
                systemName: label == "정면"
                  ? "faceid" : (label == "한쪽 25°" ? "arrow.turn.up.left" : "arrow.turn.up.right")
              )
              .font(.system(size: 24, weight: .medium)).foregroundStyle(accent)
              .frame(width: 54, height: 54).background(accent.opacity(0.10), in: Circle())
              Text(label).font(.subheadline.weight(.semibold))
            }.frame(maxWidth: .infinity)
          }
        }
        Text("정수리까지 화면에 담아 주세요. 안경은 그대로 쓰셔도 됩니다. 입을 다물고 안내에 따라 고개를 돌리세요.")
          .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        Label(
          Tracker.hasTrueDepth
            ? "가능할 때 TrueDepth 깊이값을 반영합니다. 정면에서 머리와 안경도 함께 맞춥니다."
            : "세 방향의 영상으로 얼굴형을 추정합니다. 정면에서 머리와 안경도 함께 맞춥니다.",
          systemImage: "camera.viewfinder"
        )
        .font(.footnote).foregroundStyle(muted).frame(maxWidth: .infinity, alignment: .leading)
        Toggle("정면에서 잡은 얼굴색 입히기", isOn: $tracker.wantsColor).font(.subheadline.weight(.medium))
        Label("기기 안에서만 처리하며 촬영한 사진은 저장하지 않습니다.", systemImage: "lock.fill")
          .foregroundStyle(muted).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        Button {
          explainScan = false
          tracker.beginScan()
        } label: {
          Label("맞춤 시작", systemImage: "viewfinder").frame(maxWidth: .infinity)
        }.buttonStyle(PadStyle(primary: true)).disabled(!tracker.cameraOn)
      }.padding(.horizontal, 22).navigationTitle("정밀 맞춤").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("닫기") { explainScan = false } }
    }.presentationDetents([.height(440), .large]).presentationDragIndicator(.visible)
  }

  private var help: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Text("카메라로 따라 하기").font(.headline)
          Text(
            tracker.supported
              ? "카메라를 시작하고 정면을 보세요. 첫 자세가 기준이 됩니다. 정면 맞추기 버튼을 누르면 현재 방향을 새 기준으로 삼습니다."
              : "실시간 모사는 ARKit 얼굴 추적을 지원하는 실제 iPhone이 필요합니다. 여기서는 미리 준비한 표정으로 체험할 수 있습니다.")
          Text("고개를 움직이고, 눈을 깜빡이거나 웃어 보세요. 표정 고정을 누르면 카메라가 꺼지고 마지막 표정이 남습니다.")
          Text("손가락으로 돌려 보고 두 손가락으로 확대하세요. 얼굴 편집에서 내 얼굴형을 추가로 조절할 수 있습니다.")
          Text("정밀 맞춤").font(.headline)
          Text(
            "정면과 양옆을 차례로 비춰 주세요. 한 방향만 적용하려면 여기까지를 누르세요. 깊이값이 반영되면 TrueDepth, 영상만 사용하면 정밀 맞춤으로 표시됩니다. 얼굴색은 정면에서 보인 부분만 입힙니다. 더 보기에서 기본 맞춤으로 돌아갈 수 있습니다."
          )
          Text("헤어와 안경").font(.headline)
          Text(
            "정밀 맞춤의 정면 사진에서 머리 모양과 색, 안경을 추정합니다. 헤어·안경에서 직접 바꾸거나 없음을 선택해 숨길 수 있습니다. 뒷머리와 모자, 얇거나 반사되는 테는 정확히 구분하기 어렵습니다. 안경 뒤에 가려진 눈은 재현할 수 없습니다."
          )
          Text("웹에서 만든 얼굴").font(.headline)
          Text("웹 편집기의 내보내기 메뉴에서 iPhone용 얼굴을 선택한 뒤 .forma 파일을 iPhone으로 옮겨 여세요. 표정은 카메라로 다시 적용합니다.")
          Text("개인정보").font(.headline)
          Text("카메라 영상과 추적 정보는 기기 메모리에서만 처리됩니다. 앱에서 얼굴 영상과 추적 정보를 저장하거나 전송하지 않습니다.")
          Text(
            "Google GNM OpenXR Head v4 · GLR v4 · MediaPipe SelfieMulticlass · LiteRT · Apache 2.0"
          ).font(.footnote)
            .foregroundStyle(muted)
          DisclosureGroup("라이선스") {
            Text(
              (try? String(
                contentsOf: Bundle.main.url(forResource: "GNM-LICENSE", withExtension: "txt")!,
                encoding: .utf8)) ?? ""
            ).font(.caption)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
      }.navigationTitle("Forma Live").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("닫기") { info = false } }
    }
  }
}

private struct ScanButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold))
      .padding(.horizontal, 11).frame(height: 36)
      .background(ink.opacity(0.9), in: Capsule())
      .overlay(Capsule().stroke(accent.opacity(0.38)))
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}

private struct PadStyle: ButtonStyle {
  let primary: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 16, weight: .semibold)).frame(height: 54)
      .foregroundStyle(primary ? ink : .white)
      .background(
        primary ? accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16)
      )
      .opacity(configuration.isPressed ? 0.65 : 1)
  }
}

struct Adjustments: View {
  @ObservedObject var tracker: Tracker
  @State private var group = 0
  private let groups = ["얼굴형", "눈", "코", "입"]
  private let ranges = [0..<7, 7..<13, 13..<19, 19..<25]
  private let labels = [
    "얼굴 너비", "얼굴 길이", "이마 높이", "광대 너비", "볼 볼륨", "턱 너비", "턱 길이",
    "눈 크기", "눈 사이 간격", "눈 높이", "눈꼬리 각도", "눈 돌출", "눈썹뼈 높이",
    "코 길이", "코 너비", "코 높이", "콧대 높이", "코끝 각도", "콧볼 너비",
    "입 너비", "입 위치", "윗입술 두께", "아랫입술 두께", "입술 돌출", "입꼬리 높이",
  ]
  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Text("얼굴 편집").font(.headline)
        Spacer()
        Button("전체 초기화") { tracker.edits = tracker.edits.map { _ in 0 } }.font(.subheadline)
      }
      Picker("부위", selection: $group) {
        ForEach(groups.indices, id: \.self) { i in Text(groups[i]).tag(i) }
      }.pickerStyle(.segmented)
      ScrollView {
        ForEach(ranges[group], id: \.self) { i in
          HStack {
            Text(labels[i]).font(.subheadline).frame(width: 86, alignment: .leading)
            Slider(value: $tracker.edits[i], in: -1...1, step: 0.01).accessibilityLabel(labels[i])
            Button(String(Int((tracker.edits[i] * 100).rounded()))) { tracker.edits[i] = 0 }
              .font(.subheadline.monospacedDigit()).frame(width: 44, height: 30)
              .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
          }.frame(height: 43)
        }
      }.id(group)
    }.padding(.horizontal, 20).padding(.top, 16).background(panel.ignoresSafeArea(edges: .bottom))
  }
}

private struct StylePanel: View {
  @ObservedObject var tracker: Tracker
  let close: () -> Void
  @State private var tab = 0
  private var detected: Appearance { tracker.surface?.appearance ?? Appearance() }
  private var current: Appearance { detected.applying(tracker.style) }
  private var hair: Bool { tab == 0 }
  private var titles: [String] {
    ["자동"] + (hair ? Haircut.allCases.map(\.rawValue) : Frames.allCases.map(\.rawValue))
  }
  private var selection: Int {
    if hair {
      return tracker.style.hair.flatMap { Haircut.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }
    return tracker.style.glasses.flatMap { Frames.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
  }
  private var color: Binding<Int> { hair ? $tracker.style.hairColor : $tracker.style.frameColor }
  private var colorNames: [String] {
    hair ? ["자동", "검정", "갈색", "적갈색", "금발", "회색"] : ["자동", "검정", "갈색", "은색", "금색"]
  }
  private var colors: [SIMD3<Float>] { hair ? StyleChoice.hairColors : StyleChoice.frameColors }
  private var info: String {
    if tracker.surface == nil { return "정밀 맞춤을 하면 머리와 안경을 자동으로 찾습니다." }
    if !detected.analyzed { return "인식이 어려워요. 아래에서 직접 선택해 주세요." }
    let part = hair ? detected.hair.rawValue : detected.glasses.rawValue
    return "자동 인식 · " + (part == "없음" ? (hair ? "머리카락 없음" : "안경 없음") : part)
  }
  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Button("초기화") { tracker.style = StyleChoice() }.font(.subheadline)
        Spacer()
        Picker("꾸밀 부위", selection: $tab) {
          Text("헤어").tag(0)
          Text("안경").tag(1)
        }.pickerStyle(.segmented).frame(maxWidth: 180)
        Spacer()
        Button("완료", action: close).font(.subheadline.bold())
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Label(info, systemImage: "viewfinder")
            .font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
              ForEach(titles.indices, id: \.self) { i in
                Button {
                  if hair {
                    tracker.style.hair = i == 0 ? nil : Haircut.allCases[i - 1]
                  } else {
                    tracker.style.glasses = i == 0 ? nil : Frames.allCases[i - 1]
                  }
                } label: {
                  Text(titles[i]).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selection == i ? ink : .white)
                    .padding(.horizontal, 13).frame(height: 36)
                    .background(selection == i ? accent : Color.white.opacity(0.075), in: Capsule())
                }.accessibilityAddTraits(selection == i ? .isSelected : [])
              }
            }
          }.id(tab)
          let active = hair ? current.hair != .none : current.glasses != .none
          Group {
            HStack(spacing: 11) {
              Text(hair ? "머리색" : "테 색상").font(.subheadline).frame(width: 57, alignment: .leading)
              ForEach(colors.indices, id: \.self) { i in
                let c = colors[i]
                Button {
                  color.wrappedValue = i
                } label: {
                  ZStack {
                    Circle().fill(
                      Color(.sRGBLinear, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
                    )
                    .overlay(Circle().stroke(.white.opacity(0.23))).padding(3)
                    if i == 0 {
                      Image(systemName: "wand.and.stars").font(.caption.bold()).foregroundStyle(
                        .white)
                    }
                    if color.wrappedValue == i { Circle().stroke(accent, lineWidth: 1.5) }
                  }.frame(width: 31, height: 31)
                }.accessibilityLabel(colorNames[i])
              }
            }
            if hair {
              adjustment("볼륨", $tracker.style.volume, 0.45...1.55, 1)
            } else {
              adjustment("테 크기", $tracker.style.frameScale, 0.82...1.17, 1)
              adjustment("높이", $tracker.style.frameHeight, -9...9, 0)
            }
          }.disabled(!active).opacity(active ? 1 : 0.40)
        }.padding(.vertical, 4)
      }
    }.padding(.horizontal, 16).padding(.top, 16).background(panel.ignoresSafeArea(edges: .bottom))
  }
  private func adjustment(
    _ title: String, _ value: Binding<Float>, _ bounds: ClosedRange<Float>, _ initial: Float
  ) -> some View {
    HStack {
      Text(title).font(.subheadline).frame(width: 57, alignment: .leading)
      Slider(value: value, in: bounds).accessibilityLabel(title)
      Button(
        initial == 1
          ? "\(Int((value.wrappedValue*100).rounded()))%" : "\(Int(value.wrappedValue.rounded()))"
      ) {
        value.wrappedValue = initial
      }.font(.subheadline.monospacedDigit()).frame(width: 48)
    }
  }
}
