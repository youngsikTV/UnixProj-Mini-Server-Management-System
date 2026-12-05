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

환경: Linux(Ubuntu), gcc, make, bash (검증 환경: Ubuntu 20.04 / VirtualBox, GCC 9.4.0, GNU Make 4.2.1)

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
./scripts/run.sh restart    # stop 후 다시 start
./scripts/run.sh log 50     # 최근 로그 50줄 (기본 20줄)
./scripts/run.sh clean      # 빌드 결과, 로그, pid, 백업 결과 삭제
```

- `start`는 빌드가 필요하면 먼저 빌드합니다. 이미 실행 중이면 "이미 실행 중입니다."를 출력하므로 반복 실행하지 말고 `status`로 확인하세요.
- `clean`은 `build/`, `server.log`, `server.pid`, `backup_out/`을 삭제합니다(`data/`는 유지). 서버를 먼저 `stop`한 뒤 사용하고, 평소 종료에는 `stop`을 쓰세요.
- 서버를 정상 종료하지 않으면 `/tmp`의 IPC 파일이 남을 수 있습니다. 다른 프로젝트가 같은 `/tmp/unixproj_*` 경로를 쓰면 충돌하므로 동시에 실행하지 마세요.

### ctl 명령

| 명령 | 설명 |
|---|---|
| `ctl status` | supervisor/worker 상태 + 시스템 상태 |
| `ctl watch [-d 초] [-n 횟수]` | htop 스타일 실시간 화면 (q 종료, b 즉시 백업) |
| `ctl log [-n 줄수] [-f] [-w] [-p 파일]` | 로그 보기 (`-f` 계속 따라가기, `-w` WARN 이상만) |
| `ctl backup` | 즉시 백업 요청 |
| `ctl stop` | 서버 종료 |

### watch 대시보드

`./scripts/run.sh watch`(또는 `ctl watch`)는 터미널 전체에 실시간 상태를 보여 줍니다. 화면은 기본 1초마다 갱신되고, monitor가 시스템 정보를 수집하는 주기(기본 2초)와는 별개입니다.

| 화면 항목 | 설명 |
|---|---|
| Mem / Load / Tasks | 메모리 사용량, 1분 평균 load, 프로세스 수 |
| 메모리 추이 / Load 추이 | 수집한 상태의 변화 그래프 |
| PID / NAME / STATE | 프로세스 ID, 이름, 실행 상태 |
| RESTART / UPTIME | 재시작 횟수, 가동 시간 |
| CPU% / RSS(MB) | 프로세스 CPU 사용률과 상주 메모리 |
| 최근 로그 10줄 | 백업 시작·완료, 상태 수집 등 최근 이벤트 |

- 키: `b` 즉시 백업 요청, `q` 화면 종료
- `q`는 대시보드만 종료합니다. 서버는 백그라운드에서 계속 실행되므로 완전히 끝내려면 `stop`을 실행하세요.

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

복사는 임시 파일에 쓴 뒤 `rename()`으로 교체하고, `fchmod()`와 `utimensat()`으로 권한과 수정시각을 원본과 맞춥니다.

**알려진 한계**

- 나노초 정밀도가 낮은 파일 시스템에 백업하면 나노초가 달라져 불필요한 재복사가 반복될 수 있습니다.
- 크기·권한·수정시각이 모두 같으면 내용이 달라도 감지하지 않습니다(내용 해시 비교는 하지 않음).
- 권한만 바뀌어도 파일 전체를 다시 복사합니다(메타데이터만 갱신하는 방식보다 비효율적).
- 소유자(chown)와 ACL 변경은 비교하지 않으며, 원본에서 삭제된 파일을 백업본에서 지우지 않습니다(미러링 아님).
- `utimensat()`의 반환값은 검사하지 않습니다.

## 사용 예

```bash
./scripts/run.sh start
echo "hello" > data/b.txt       # 원본에 파일 추가
./scripts/run.sh backup         # 즉시 백업
ls backup_out                   # b.txt 가 복사됨
./scripts/run.sh log            # '복사 1' 로그 확인
./scripts/run.sh stop
```

`run.sh backup`은 요청만 전달하며 복사 완료를 알려 주지 않습니다. 결과는 잠시 뒤 직접 확인하세요. 기존 파일을 덮어쓰지 않도록 `mktemp`로 시연 파일을 만드는 예입니다.

```bash
DEMO_FILE=$(mktemp data/demo.XXXXXX)
echo "Final Project Backup Demo" > "$DEMO_FILE"
chmod 640 "$DEMO_FILE"
./scripts/run.sh backup
DEMO_BACKUP="backup_out/${DEMO_FILE##*/}"
for i in {1..10}; do cmp -s "$DEMO_FILE" "$DEMO_BACKUP" && break; sleep 1; done

cmp "$DEMO_FILE" "$DEMO_BACKUP"; echo $?                        # 0 이면 내용 일치
stat -c '%a %s %y %n' "$DEMO_FILE" "$DEMO_BACKUP"               # 권한·크기·mtime 일치 확인
```

### 종료 후 확인

```bash
./scripts/run.sh stop
./build/ctl status                      # 서버가 없다는 안내(오류)가 나오면 정상
test ! -e /tmp/unixproj_monitor.shm; echo $?    # 0: 공유 메모리 삭제됨
test ! -e /tmp/unixproj_cmd.fifo; echo $?       # 0: 명령 FIFO 삭제됨
pgrep -a -x monitor                     # 출력이 없으면 남은 프로세스 없음
```

### 문제 해결

| 현상 | 확인 및 조치 |
|---|---|
| `make: 'all'을(를) 위해 할 일이 없습니다` | 정상입니다(다시 빌드할 대상 없음). `echo $?`가 0인지 확인 |
| "이미 실행 중입니다" | `./scripts/run.sh status`로 상태를 확인하고 `start`를 반복하지 않음 |
| 서버 시작 실패, `status` 오류 | 프로젝트 최상위 폴더인지, `build/`에 실행 파일 4개가 있는지, `server.log`를 확인 |
| `backup` 후 파일이 보이지 않음 | 요청 직후에는 아직 복사 중일 수 있음. 로그에서 완료를 확인하고 `ls`, `cmp`, `stat`으로 검증 |
| 종료 후 `/tmp/unixproj_*`가 남아 있음 | 관련 프로세스와 `server.log`를 먼저 확인. 무조건 삭제하거나 강제 종료하지 않음 |
| `scripts/*.sh: 허가 거부` | `chmod +x scripts/*.sh` |

## 테스트

```bash
make test                       # 또는 ./scripts/test.sh
```

`scripts/test.sh`가 `make clean`과 `make`를 직접 수행한 뒤 임시 디렉터리에서 서버를 직접 시작·종료하며 통합 검사를 하고 `PASS / FAIL` 개수를 출력합니다. 서버를 실행 중일 때는 먼저 `stop`하고 실행하세요. 기존 검사 31개와 backup 회귀 테스트 11개를 합쳐 총 42개이며, 최종 검증에서 `PASS 42 / FAIL 0`이었습니다(검증 환경 기준, 다른 버전에서는 항목 수가 다를 수 있음).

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
| [8] backup 회귀 테스트 | 아래 11개 |

| ID | 검증 항목 | 통과 기준 |
|---|---|---|
| R01 | 최초 백업 | 내용·권한·mtime 일치, 복사 1 |
| R02 | 권한 640 → 600 | 복사 1, 속성·내용 일치 |
| R03 | 권한 600 → 644 | 복사 1, 속성·내용 일치 |
| R04 | 나노초 0 → 비영 + 내용 변경 | 복사 1, 변경 데이터·mtime 일치 |
| R05 | 나노초 비영 → 0 | 복사 1, mtime 일치 |
| R06 | 나노초 비영 → 다른 비영 | 복사 1, mtime 일치 |
| R07 | 중복 복사 방지 (나노초 0) | 복사 0, 변경 없음 1 |
| R08 | 중복 복사 방지 (나노초 비영) | 복사 0, 변경 없음 1 |
| R09 | 스레드 1개 / 4개 | 각각 파일 20개 복사, 결과 일치 |
| R10 | 존재하지 않는 원본 경로 | 종료 코드 1, 오류 로그, 대상 미생성 |
| R11 | 스레드 수 0 / 17 | 각각 종료 코드 1, 오류 로그, 대상 미생성 |

## 수정 이력 (버그 보고)

백업·통합 테스트 담당이 `src/backup.c`와 `scripts/test.sh`를 점검하여 아래 3건을 재현하고 수정했습니다(2026.11.30 ~ 12.01). 각 항목은 수정 전 실패를 재현한 뒤 수정 후 같은 조건에서 통과하는 것까지 확인했습니다.

| 번호 | 분류 | 현상 | 원인 | 수정 위치 |
|---|---|---|---|---|
| BUG-001 | 기능 | 크기·mtime이 같고 `chmod`로 권한만 바뀐 파일이 백업되지 않음 (원본 600, 백업본 640 유지) | `needs_copy()`가 권한을 비교하지 않음 (`chmod`는 mtime을 바꾸지 않음) | `src/backup.c` — `st_mode & 07777` 비교 3줄 추가 |
| BUG-002 | 기능 | 백업본 mtime 나노초가 0이면 같은 초 안에서 같은 크기로 내용이 바뀐 파일이 백업되지 않음 | 나노초 비교 조건에 `백업본 나노초 != 0`이 포함되어 비교를 생략 | `src/backup.c` — 나노초를 직접 비교 |
| BUG-003 | 테스트 | monitor 단독 실행 테스트에서 WARN 로그는 통과하나 "공유 메모리 삭제" 검사가 실패 (`PASS 30 / FAIL 1`, `/tmp/unixproj_monitor.shm` 696바이트 잔존) | `monitor \| grep -q`에서 grep이 일치 직후 파이프를 닫아 monitor가 SIGPIPE(종료 코드 141)로 종료되어 정리 경로를 마치지 못함 | `scripts/test.sh` — 출력을 파일에 저장한 뒤 grep (`monitor.c`, `ipc.c`는 수정하지 않음) |

수정 전후 결과는 다음과 같습니다.

| 번호 | 수정 전 | 수정 후 |
|---|---|---|
| BUG-001 | 복사 0 / 변경 없음 1, 권한 600 / 640 | 복사 1 (16B), 권한 600 / 600 |
| BUG-002 | 복사 0 / 변경 없음 1, 내용 Next / Test (`diff` 1) | 복사 1 (15B), 내용·나노초 일치 (`diff` 0) |
| BUG-003 | `PASS 30 / FAIL 1` | `PASS 31 / FAIL 0` → 회귀 11개 추가 후 `PASS 42 / FAIL 0` |

검증 범위는 Ubuntu 20.04(VirtualBox, ext4)의 준비된 테스트 데이터입니다. ACL·소유권, 다른 파일 시스템의 시간 정밀도, 대규모 부하와 동시 수정은 검증하지 않았습니다. SIGKILL 상황과 `write()` 호출 단위의 SIGPIPE 발생 위치도 추적하지 않았습니다.
