#!/bin/bash
#
# test.sh - 통합 테스트 (빌드 -> 실행 -> 기능 확인 -> 종료/정리 확인)
#
# 사용법: scripts/test.sh
# 결과: 항목별 PASS/FAIL 과 요약을 출력하고, 하나라도 실패하면 종료 코드 1
#
# 사용한 셸 기능: 함수, 반복문, 조건문, trap(종료 시 정리), 임시 디렉터리, 명령 치환
#

ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
BIN="$ROOT/build"
PASS=0
FAIL=0
SERVER_PID=""

# ---- 도우미 함수 ----------------------------------------------------------

# check "설명" 명령...   : 명령이 성공(종료 코드 0)하면 PASS
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then
        echo "  [PASS] $desc"; PASS=$((PASS + 1))
    else
        echo "  [FAIL] $desc"; FAIL=$((FAIL + 1))
    fi
}

# wait_for 초 명령...    : 명령이 성공할 때까지 0.2초 간격으로 최대 N초 기다린다
wait_for() {
    local limit=$(( $1 * 5 )); shift
    local i
    for ((i = 0; i < limit; i++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.2
    done
    return 1
}

# ctl status 출력에서 worker 의 pid 를 꺼낸다.  예) worker_pid monitor -> 12345
worker_pid() {
    "$BIN/ctl" status 2>/dev/null | sed -n "s/^$1 *: pid=\([0-9]*\).*/\1/p"
}

# 종료할 때(정상/비정상/Ctrl-C 모두) 서버와 임시 파일을 정리한다
cleanup() {
    if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
        kill -INT "$SERVER_PID" 2>/dev/null
        sleep 1
    fi
    [ -n "$WORK" ] && rm -rf "$WORK"
}
trap cleanup EXIT

# ---- 1. 빌드 ---------------------------------------------------------------
echo "[1] 빌드"
cd "$ROOT" || exit 1
make clean >/dev/null
BUILD_LOG=$(make 2>&1)
check "make 성공"            test -x "$BIN/server" -a -x "$BIN/monitor" -a -x "$BIN/backup" -a -x "$BIN/ctl"
check "컴파일 경고 없음"     test -z "$(echo "$BUILD_LOG" | grep -i warning)"

# 서버가 data/, backup_out/, server.log 를 작업 디렉터리에 만들므로 임시 디렉터리에서 실행한다
WORK=$(mktemp -d)
cd "$WORK" || exit 1
mkdir -p data/sub
echo "version 1" > data/a.txt
echo "nested"    > data/sub/b.txt
ln -s a.txt data/link

# ---- 2. 서버 시작 ----------------------------------------------------------
echo "[2] 서버 시작"
"$BIN/server" -l "$WORK/server.log" >/dev/null 2>&1 &
SERVER_PID=$!
check "ctl 이 서버에 연결됨(FIFO)"          wait_for 5 "$BIN/ctl" status
check "monitor worker 실행 중"              test -n "$(worker_pid monitor)"
check "backup worker 실행 중"               test -n "$(worker_pid backup)"
check "logger 프로세스 실행 중"             sh -c "'$BIN/ctl' status | grep -q 'logger.*실행 중'"

# ---- 3. monitor / 공유 메모리 ----------------------------------------------
echo "[3] monitor (mmap 공유 메모리)"
check "시스템 상태 출력(monitor CPU)"       wait_for 6 sh -c "'$BIN/ctl' status | grep -q 'monitor CPU'"
check "공유 메모리 파일 존재"               test -e /tmp/unixproj_monitor.shm

# ---- 4. backup --------------------------------------------------------------
echo "[4] backup (증분 백업)"
check "시작 직후 첫 백업 수행"              wait_for 6 test -f backup_out/a.txt
check "하위 디렉터리와 심벌릭 링크 백업"    test -f backup_out/sub/b.txt -a -L backup_out/link
echo "version 2" > data/a.txt
echo "new file"  > data/c.txt
check "ctl backup 요청 접수"                "$BIN/ctl" backup
check "변경된 파일만 갱신됨"                wait_for 6 sh -c "grep -q 'version 2' backup_out/a.txt && test -f backup_out/c.txt"
check "원본과 백업본이 동일(diff -r)"       diff -r data backup_out
check "백업 완료 로그 존재"                 grep -q "백업 완료" "$WORK/server.log"
check "SIGUSR1 으로 즉시 백업 전달"         sh -c "kill -USR1 $SERVER_PID && sleep 1 && grep -q 'SIGUSR1 수신' '$WORK/server.log'"

# ---- 4-1. ctl 화면 ----------------------------------------------------------
echo "[4-1] ctl 화면 (status / log / watch)"
check "status 에 막대·추이 그래프 표시"     sh -c "'$BIN/ctl' status | grep -q '메모리 추이'"
check "ctl log 가 로그 파일을 찾아 출력"    sh -c "'$BIN/ctl' log -n 200 | grep -q 'supervisor 시작'"
check "ctl watch 에 프로세스 표 표시"       sh -c "'$BIN/ctl' watch -n 1 | grep -q 'RESTART'"
check "ctl watch 에 최근 로그 10줄 표시"    sh -c "'$BIN/ctl' watch -n 2 -d 0.5 | grep -q '최근 로그'"

# ---- 5. 자동 재시작 --------------------------------------------------------
echo "[5] worker 자동 재시작"
OLD_PID=$(worker_pid monitor)
kill -9 "$OLD_PID" 2>/dev/null
check "monitor 를 강제 종료하면 다시 실행됨" wait_for 6 sh -c "p=\$('$BIN/ctl' status | sed -n 's/^monitor *: pid=\\([0-9]*\\).*/\\1/p'); test -n \"\$p\" -a \"\$p\" != '$OLD_PID'"
check "재시작 로그 존재"                    grep -q "monitor 재시작" "$WORK/server.log"
check "ctl log -w 는 WARN/ERROR 만 출력"    sh -c "'$BIN/ctl' log -w -n 50 | grep -q 'WARN' && ! '$BIN/ctl' log -w -n 50 | grep -q 'INFO'"
check "좀비 프로세스 없음"                  test -z "$(ps -o stat= --ppid "$SERVER_PID" | grep Z)"

# ---- 6. 종료 ---------------------------------------------------------------
echo "[6] 종료와 정리"
check "ctl stop 명령 접수"                  "$BIN/ctl" stop
check "서버 프로세스 종료"                  wait_for 6 sh -c "! kill -0 $SERVER_PID"
check "명령 FIFO 삭제됨"                    test ! -e /tmp/unixproj_cmd.fifo
check "공유 메모리 파일 삭제됨"             test ! -e /tmp/unixproj_monitor.shm
check "남은 worker 프로세스 없음"           test -z "$(pgrep -x monitor; pgrep -x backup)"
check "서버 없을 때 ctl 은 오류 코드 반환"  sh -c "! '$BIN/ctl' status"

# ---- 7. monitor 임계값 경고 ------------------------------------------------
echo "[7] monitor 임계값 경고 (단독 실행)"

# BUG-003: Monitor 종료 후 로그를 검사하여 SIGPIPE 방지
check "임계값을 넘으면 WARN 로그" sh -c '
    timeout --preserve-status -k 2 3 "$1" -i 1 -m 1 -L 0.01 > "$2" 2>&1 &&
    grep -q "WARN.*임계값" "$2"
' sh "$BIN/monitor" "$WORK/monitor_standalone.log"

check "monitor 종료 후 공유 메모리 삭제"    test ! -e /tmp/unixproj_monitor.shm

# ---- 8. Backup regression ---------------------------------------------------
echo "[8] backup 회귀 테스트"
REG="$WORK/backup_regression"
mkdir -p "$REG" || exit 1

reg_time() { touch -m -d "2024-06-15 12:30:45.$2 +0900" "$1"; }
reg_same() {
    local a b
    a=$(stat -c '%a %s %y' "$1") || return 1
    b=$(stat -c '%a %s %y' "$2") || return 1
    cmp -s "$1" "$2" && [ "$a" = "$b" ] || {
        printf '불일치: %s / %s\n원본: %s\n백업: %s\n' "$1" "$2" "$a" "$b"; return 1;
    }
}
reg_run() {
    local d="$1" out="$2" t="$3" c="$4" s="$5" log="$1/backup.log"
    "$BIN/backup" -s "$d/data" -d "$d/$out" -t "$t" -o > "$log" 2>&1 &&
    grep -Fq "백업 완료: 복사 $c, 변경없음 $s," "$log" &&
    grep -Fq '오류 0,' "$log" && grep -Fq "복사 스레드 ${t}개" "$log" || { cat "$log"; return 1; }
}
reg_prepare() {
    local d="$1" mode="$2" ns="$3"
    mkdir -p "$d/data" "$d/out" &&
    printf 'Timestamp Test\n' > "$d/data/a.txt" &&
    chmod "$mode" "$d/data/a.txt" && reg_time "$d/data/a.txt" "$ns" &&
    [ "$(stat -c '%y' "$d/data/a.txt" | cut -d. -f2 | cut -d' ' -f1)" = "$ns" ] &&
    reg_run "$d" out 4 1 0 && reg_same "$d/data/a.txt" "$d/out/a.txt"
}
reg_mode() {
    local d="$1"
    reg_prepare "$d" "$2" 123456789 && chmod "$3" "$d/data/a.txt" &&
    reg_run "$d" out 4 1 0 && reg_same "$d/data/a.txt" "$d/out/a.txt"
}
reg_nsec() {
    local d="$1"
    reg_prepare "$d" 664 "$2" || return 1
    if [ "$4" = yes ]; then printf 'Timestamp Next\n' > "$d/data/a.txt" || return 1; fi
    reg_time "$d/data/a.txt" "$3" &&
    [ "$(stat -c '%y' "$d/data/a.txt" | cut -d. -f2 | cut -d' ' -f1)" = "$3" ] &&
    reg_run "$d" out 4 1 0 && reg_same "$d/data/a.txt" "$d/out/a.txt"
}
reg_skip() {
    reg_prepare "$1" 664 "$2" && reg_run "$1" out 4 0 1 && reg_same "$1/data/a.txt" "$1/out/a.txt"
}
reg_threads() {
    local d="$1" i f
    mkdir -p "$d/data/sub" "$d/out1" "$d/out4" || return 1
    for i in {1..20}; do
        printf 'parallel file %s\n' "$i" > "$d/data/sub/f$i.txt" &&
        chmod 640 "$d/data/sub/f$i.txt" && reg_time "$d/data/sub/f$i.txt" 123456789 || return 1
    done
    reg_run "$d" out1 1 20 0 && reg_run "$d" out4 4 20 0 &&
    diff -r "$d/data" "$d/out1" && diff -r "$d/data" "$d/out4" || return 1
    for f in "$d"/data/sub/*.txt; do
        reg_same "$f" "$d/out1/sub/${f##*/}" && reg_same "$f" "$d/out4/sub/${f##*/}" || return 1
    done
}
reg_missing() {
    local d="$1" rc
    mkdir -p "$d" || return 1
    "$BIN/backup" -s "$d/missing" -d "$d/out" -o > "$d/backup.log" 2>&1
    rc=$?
    [ "$rc" -eq 1 ] && grep -Fq '원본 디렉터리를 찾을 수 없음' "$d/backup.log" && [ ! -e "$d/out" ]
}
reg_invalid_threads() {
    local d="$1" rc t
    mkdir -p "$d/data" || return 1
    for t in 0 17; do
        "$BIN/backup" -s "$d/data" -d "$d/out" -t "$t" -o > "$d/backup.log" 2>&1
        rc=$?
        [ "$rc" -eq 1 ] && grep -Fq '스레드 수는 1~16' "$d/backup.log" && [ ! -e "$d/out" ] || return 1
    done
}
# 기존 통합 테스트 집계에 합산하고 실패 시 진단 출력
reg_check() {
    local desc="$1" output; shift
    if output=$("$@" 2>&1); then
        echo "  [PASS] $desc"; PASS=$((PASS + 1))
    else
        echo "  [FAIL] $desc"; FAIL=$((FAIL + 1))
        [ -z "$output" ] || printf '%s\n' "$output"
    fi
}
reg_check "최초 백업: 내용/권한/mtime 보존" reg_prepare "$REG/initial" 640 123456789
reg_check "BUG-001: 권한 640 -> 600" reg_mode "$REG/mode_down" 640 600
reg_check "BUG-001: 권한 600 -> 644" reg_mode "$REG/mode_up" 600 644
reg_check "BUG-002: 나노초 0 -> 비영 및 변경 데이터 복사" reg_nsec "$REG/nsec_up" 000000000 123456789 yes
reg_check "나노초 비영 -> 0" reg_nsec "$REG/nsec_down" 123456789 000000000 no
reg_check "나노초 비영 -> 다른 비영" reg_nsec "$REG/nsec_change" 123456789 987654321 no
reg_check "중복 복사 방지: 나노초 0" reg_skip "$REG/skip_zero" 000000000
reg_check "중복 복사 방지: 나노초 비영" reg_skip "$REG/skip_nonzero" 123456789
reg_check "스레드 1개/4개: 파일 20개 복사 결과 일치" reg_threads "$REG/threads"
reg_check "존재하지 않는 원본 경로: 오류 반환" reg_missing "$REG/missing"
reg_check "스레드 수 범위 초과(0/17): 오류 반환" reg_invalid_threads "$REG/invalid_threads"

# ---- 요약 ------------------------------------------------------------------
echo
echo "결과: PASS $PASS / FAIL $FAIL"
[ "$FAIL" -eq 0 ]
