# Audio Hooks

짧은 영어 오디오 "훅" 세트를 아이폰에서 무한 반복으로 듣는 정적 재생 페이지. 빌드 도구는 없다.

```
index.html                 재생 페이지 (HTML, CSS, JS가 한 파일)
sw.js, app.webmanifest     홈 화면 앱, 오프라인 저장
icons/                     앱 아이콘
sets/index.json            세트 목록
sets/<세트>/manifest.json  트랙 목록, 스크립트(영어), 뜻(한국어)
sets/<세트>/*.mp3          훅별 파일, 전체 파일, 드릴 파일
scripts/build_set.sh       클립을 병합해 세트를 만든다
scripts/serve.py           로컬 확인용 서버
```

## 새 세트 추가 절차

1. `clips/<세트>/`에 훅별 예문 클립과 강의 클립을 넣고, `scripts/set.example.json`을 `clips/<세트>/set.json`으로 복사해 제목, 훅 단어, 스크립트, 뜻, 클립 파일 이름을 적는다.
2. `scripts/build_set.sh clips/<세트>`를 실행한다. `sets/<세트>/`에 mp3와 `manifest.json`이 생기고 `sets/index.json`에 세트가 등록된다.
3. `python3 scripts/serve.py`를 실행하고 `http://localhost:8000/?set=<세트>`에서 재생과 스크립트를 확인한다.
4. `git add sets clips && git commit -m "세트 추가: <세트>" && git push`로 올린다. 1~2분 뒤 https://yjgwak.github.io/audio-hooks/ 에 반영된다.
5. 아이폰에서 페이지를 다시 열고 세트 선택에서 새 세트를 고른다.

## 병합 규격 (build_set.sh)

- 훅 파일: 예문 → 3초 공백 → 강의 → 1.5초 공백
- 전체 파일: 훅 파일을 차례로, 훅마다 뒤에 2초 공백
- 드릴 파일: 예문만 차례로, 예문마다 뒤에 5초 공백
- 음량: 클립마다 `loudnorm I=-16:TP=-1.5:LRA=11`, 형식: 44.1kHz mono, mp3 128k
- 필요한 도구: `ffmpeg`, `jq`. 이미 있는 세트는 `--force`를 줘야 덮어쓴다.

## 재생 방식

- 훅 목록은 한 곡 반복, 전체 반복(기본), 셔플 중 하나로 끝없이 돈다. 전체 파일과 드릴 파일은 고르면 그 파일만 반복한다.
- `<audio>` 요소 하나를 계속 쓰고 트랙이 끝나면 `src`만 바꾼다. 첫 재생은 화면을 눌러 시작한다.
- 잠금 화면에는 제목과 이전, 다음 버튼이 나온다(Media Session).
- "오프라인 저장"을 누르면 그 세트의 mp3를 기기에 저장한다. 누르지 않으면 매번 네트워크에서 읽는다.
- 같은 Wi-Fi의 아이폰에서 미리 보려면 `python3 scripts/serve.py --lan`. 이때는 https가 아니어서 오프라인 저장과 홈 화면 앱 동작은 확인할 수 없다.

## 주의

- 호스팅은 GitHub Pages다. 저장소 `yjgwak/audio-hooks`의 `main` 브랜치가 그대로 공개된다(저장소와 주소 모두 공개).
- mp3가 들어간 푸시가 `HTTP 400`으로 실패하면 `git config http.postBuffer 157286400`을 한 번 실행하고 다시 푸시한다.
- ElevenLabs API 키와 서명된 다운로드 주소는 이 폴더에 넣거나 커밋하지 않는다.
- 원본 클립(`clips/` 안의 오디오)은 `.gitignore`로 저장소에서 빠진다. `set.json`만 커밋된다.
