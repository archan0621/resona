# Resona

같은 곡의 원본 WAV와 마스터 WAV를 비교하는 macOS 앱. 파일 두 개를 선택하고 **Analyze**를 누르면 로컬에서 분석하고 결과를 한 화면에 표시한다.

## 빌드

Xcode 27.2를 사용하며 macOS 14 이상을 대상으로 한다. 최초 설정 시 JUCE와 libebur128의 소스를 내려받는다.

```sh
./Scripts/bootstrap.sh
xcodebuild -project Resona.xcodeproj -scheme Resona -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath .build build
```

빌드 결과는 `.build/Build/Products/Debug/Resona.app`에 있다. Xcode에서 `Resona.xcodeproj`를 열고 **Resona → My Mac**을 선택해도 된다.

## 분석 결과

- **Loudness**는 전체 파일을 각자의 샘플레이트에서 측정한다. 통합 LUFS, True Peak, 라우드니스 레인지의 전후 값과 차이를 보여준다.
- **Time alignment**는 샘플레이트를 맞춘 뒤 두 파일의 시작 오프셋, 공통 구간 길이, 파형 상관도를 표시한다. 정렬 신뢰도가 낮으면 전체 파일의 음량만 표시한다.
- **Dynamics**는 공통 구간의 RMS 타임라인, 평균 RMS 변화, 크레스트 팩터 변화, 큰 구간과 작은 구간에 적용된 게인의 차이를 표시한다.
- **Frequency balance**는 공통 구간에서 전체 RMS 게인 차이를 제거하고 대역별 상대 에너지 변화를 비교한다.
- **Stereo**는 공통 구간의 Side/Mid 에너지 비율과 좌우 채널 상관도를 비교한다. 모노 입력의 스테레오 지표는 비워 둔다.

모노·스테레오 8–192 kHz WAV를 지원한다. 공통 샘플레이트를 기준으로 두 파일의 합계가 4,800만 프레임 이하여야 한다. 48 kHz에서 길이가 같은 두 파일은 각각 약 8분 20초까지 비교할 수 있다. 측정 결과는 WAV에 나타난 변화를 설명하며, 내부 이펙터나 설정을 특정하려면 별도 실험이 필요하다.

`App/`은 SwiftUI와 Swift Charts를 사용한다. `Engine/`은 WAV 디코딩, 시간 정렬, 분석을 수행하고 Swift–C++ 상호운용으로 읽기 결과를 전달한다. `Scripts/bootstrap.sh`는 의존성 버전을 고정한다.

## 테스트

Xcode의 **Product → Test** 또는 아래 명령으로 실행한다.

```sh
xcodebuild -project Resona.xcodeproj -scheme Resona \
  -destination 'platform=macOS' -derivedDataPath .build test
```

합성 WAV로 지연과 앞부분 잘림, 44.1↔48 kHz 변환, 게인과 주파수 변화의 분리, 스테레오 폭, 다이내믹, 무음 및 서로 다른 곡 처리를 검증한다.
