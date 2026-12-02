# 미니 서버 관리 시스템

UNIX 시스템 프로그래밍 기말 프로젝트. 여러 프로세스가 **pipe, FIFO, mmap 공유 메모리, 시그널**로 협력하여 서버 상태를 감시하고 파일을 자동 백업하는 C 프로그램입니다.

## 주요 기능

| 구성 요소 | 역할 |
|---|---|
| **supervisor** (`build/server`) | logger, monitor, backup을 `fork/exec`로 실행하고, 종료되면 SIGCHLD로 회수해 자동 재시작(최대 5회). ctl 명령을 FIFO로 받아 처리 |
| **logger** | supervisor의 자식 프로세스. pipe로 받은 로그를 `server.log`에 기록 |
| **monitor** (`build/monitor`) | 2초마다 CPU·메모리·load·프로세스 수를 수집해 공유 메모리에 기록. 임계값 초과 시 경고 로그 |
| **backup** (`build/backup`) | `data/`를 `backup_out/`으로 증분 백업(크기·수정시각(나노초)·권한이 바뀐 파일만 복사). 스레드 풀로 병렬 복사 |
| **ctl** (`build/ctl`) | 사용자 명령 도구. 상태 조회, 실시간 대시보드, 로그 보기, 즉시 백업, 종료 |

## 시스템 구성

```
        명령 (FIFO)
 ctl  ───────────────►  supervisor ──pipe──► logger ──► server.log
  ▲  ◄───────────────      │   │
  │      응답 (FIFO)       │   │ fork/exec
  │                        ▼   ▼
  │                   monitor  backup (스레드 풀)
  │                      │        │
  │   mmap 읽기          │        └─ 로그 pipe
  └──────  공유 메모리 ◄─┘  mmap 기록
```

- 명령·응답: FIFO (`/tmp/unixproj_cmd.fifo`, 클라이언트별 응답 FIFO)
- 시스템 상태: mmap 공유 메모리 (`/tmp/unixproj_monitor.shm`), seqlock으로 읽기/쓰기 일관성 확보
- 로그: pipe → logger → 파일
- 즉시 백업: ctl → supervisor → backup에 `SIGUSR1`

## 적용한 수업 내용

| 단원 | 사용한 기능 |
|---|---|
| 파일 입출력·파일 다루기 | `open/read/write`, `lstat`, `mkdir`, 파일 복사, `fchmod`, `utimensat`(권한·수정시각 보존), 나노초 단위 수정시각·권한 비교 |
| 디렉터리 | `opendir/readdir`, 재귀 탐색 |
| 시스템·프로세스 정보 | `sysinfo`, `uname`, `getpwuid`, `/proc/meminfo`, `times` |
| 프로세스 생성과 실행 | `fork`, `exec`, `waitpid`, 자동 재시작 |
| 시그널 | `sigaction`, `sigprocmask`, `pselect`, `SIGCHLD`, `SIGUSR1`, `SIGALRM` |
| 메모리 매핑 | `mmap` 공유 메모리, 읽기 전용 매핑 |
| 파이프 | `pipe`(로그), `mkfifo`(명령/응답) |
| 스레드 | `pthread` 스레드 풀(mutex + cond), logger mutex |
| 쉘 프로그래밍 | `scripts/run.sh`, `scripts/test.sh` |

## 폴더 구조

```
.
├── Makefile
├── include/        common.h, ipc.h, logger.h, ui.h
├── src/            main.c, logger.c, ipc.c, monitor.c, backup.c, ctl.c, ui.c
├── scripts/        run.sh (실행 도우미), test.sh (통합 테스트)
├── data/           백업 원본 (샘플)
└── build/          빌드 결과 (git 제외)
```

## 빌드와 실행

환경: Linux(Ubuntu), gcc, make

```bash
git clone https://github.com/youngsikTV/UnixProj-Mini-Server-Management-System.git
cd UnixProj-Mini-Server-Management-System
make                        # build/ 아래에 server, monitor, backup, ctl 생성
chmod +x scripts/*.sh       # 실행 권한이 없을 때
```

### 실행 도우미

모든 명령은 프로젝트 최상위 폴더에서 실행합니다.

```bash
./scripts/run.sh start      # 빌드 후 서버를 백그라운드로 실행
./scripts/run.sh status     # 서버/worker 상태와 시스템 상태
./scripts/run.sh watch      # 실시간 대시보드 (q: 종료, b: 즉시 백업)
./scripts/run.sh backup     # 즉시 백업 요청
./scripts/run.sh log        # 최근 로그
./scripts/run.sh stop       # 서버와 모든 worker 종료
./scripts/run.sh clean      # 로그, pid, 백업 결과 삭제
```

### ctl 명령

| 명령 | 설명 |
|---|---|
| `ctl status` | supervisor/worker 상태 + 시스템 상태 |
| `ctl watch [-d 초] [-n 횟수]` | htop 스타일 실시간 화면 (q 종료, b 즉시 백업) |
| `ctl log [-n 줄수] [-f] [-w] [-p 파일]` | 로그 보기 (`-f` 계속 따라가기, `-w` WARN 이상만) |
| `ctl backup` | 즉시 백업 요청 |
| `ctl stop` | 서버 종료 |

### 개별 프로그램 옵션

```
monitor  [-i 주기(초)] [-m 메모리%] [-L load] [-h]
backup   [-s 원본] [-d 백업위치] [-i 주기(초)] [-t 스레드수(1~16)] [-o] [-h]
```

- backup 기본값: 원본 `data`, 대상 `backup_out`, 주기 30초, 스레드 4개
- `SIGUSR1`을 받으면 즉시 백업, `SIGTERM`/`SIGINT`는 종료

### 증분 백업의 변경 판정

백업본이 없거나, 아래 중 하나라도 원본과 다르면 해당 파일을 복사합니다. 복사 후 백업본의 권한과 수정시각(나노초)을 원본과 똑같이 맞추므로 다음 실행에서는 건너뜁니다.

| 비교 항목 | 설명 |
|---|---|
| 파일 종류 | 일반 파일이 아니면(디렉터리, 심볼릭 링크 등) 다시 처리 |
| 권한 (`st_mode & 07777`) | `chmod`만 바뀌어도 복사 (BUG-001) |
| 크기, 수정시각 초 단위 | 다르면 복사 |
| 수정시각 나노초 | 0이어도 비교하여 복사 (BUG-002) |

- 나노초 정밀도가 낮은 파일 시스템에 백업하는 경우에는 불필요한 재복사가 발생할 수 있습니다.
- 파일 내용만 바뀌고 크기와 수정시각이 모두 그대로인 경우는 감지하지 않습니다.

## 사용 예

```bash
./scripts/run.sh start
echo "hello" > data/b.txt       # 원본에 파일 추가
./scripts/run.sh backup         # 즉시 백업
ls backup_out                   # b.txt 가 복사됨
./scripts/run.sh log            # '복사 1' 로그 확인
./scripts/run.sh stop
```

## 테스트

```bash
make test                       # 또는 ./scripts/test.sh
```

`scripts/test.sh`가 `make clean`과 `make`를 직접 수행한 뒤 통합 검사를 하고 `PASS / FAIL` 개수를 출력합니다.

| 단계 | 검사 내용 |
|---|---|
| [1] 빌드 | 경고 없이 빌드되는지 |
| [2] 서버 시작 | supervisor와 worker(logger/monitor/backup) 실행 |
| [3] monitor | mmap 공유 메모리 생성과 값 갱신 |
| [4] backup | 증분 백업(추가·수정·재실행 시 건너뜀) |
| [4-1] ctl 화면 | `status` / `log` / `watch` 출력 |
| [5] 자동 재시작 | worker를 강제 종료했을 때 supervisor가 다시 실행 |
| [6] 종료와 정리 | `ctl stop` 후 프로세스·공유 메모리 정리, 서버 없을 때 `ctl`의 오류 코드 |
| [7] 임계값 경고 | monitor 단독 실행 시 WARN 로그 (종료 후 로그 파일을 검사해 SIGPIPE 영향 제거, BUG-003) |
| [8] backup 회귀 테스트 | 최초 백업의 내용·권한·mtime 보존, 권한 변경 감지(640→600, 600→644), 나노초 변경 감지(0↔비영, 비영→다른 비영), 변경 없을 때 중복 복사 방지, 스레드 1개/4개 결과 일치(파일 20개), 존재하지 않는 원본 경로와 스레드 수 범위(0/17) 오류 처리 |

## 수정 이력 (버그 보고)

| 번호 | 내용 | 수정 위치 |
|---|---|---|
| BUG-001 | `chmod`로 권한만 바뀐 파일을 증분 백업이 감지하지 못함 | `src/backup.c` (`needs_copy`) |
| BUG-002 | 백업본 수정시각의 나노초가 0이면 나노초 비교를 생략해 같은 초 안의 수정을 놓침 | `src/backup.c` (`needs_copy`) |
| BUG-003 | 테스트에서 `grep -q`가 파이프를 먼저 닫아 monitor가 SIGPIPE로 죽고 공유 메모리가 남음 | `scripts/test.sh` |
