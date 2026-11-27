CC = cc
CSTD = -std=c11
WARN = -Wall -Wextra -Werror

MODE ?= dev
ifeq ($(MODE),release)
OPT = -O2
else
OPT = -O0 -g
endif

# Opt-in debug instrumentation (src/debug.c): bus watchpoints and a triggered
# snapshot. Off by default so the bus path carries no hook in a normal build.
DEBUG_TOOLS ?= 0
ifeq ($(DEBUG_TOOLS),1)
DEBUG_DEF = -DDEBUG_TOOLS=1
else
DEBUG_DEF =
endif

CFLAGS = $(CSTD) $(WARN) $(OPT) $(DEBUG_DEF)
# The Lorenz conformance runner always builds at -O2, regardless of MODE: it is a
# long batch job, never stepped in a debugger.
LORENZ_CFLAGS = $(CSTD) $(WARN) -O2

# SDL2 is linked into the emulator binary only; the Lorenz test runner stays
# headless (no display dependency).
SDL_CFLAGS := $(shell sdl2-config --cflags 2>/dev/null)
SDL_LIBS := $(shell sdl2-config --libs 2>/dev/null)

SRC = $(wildcard src/*.c)
BIN = build/c64

# The core source list, the unit suite list and the slow suite list each live in one
# tracked file, read by this Makefile and by CMakeLists.txt, so the two builds cannot
# drift apart. A missing file reads as empty, which would build and run nothing, so it
# is an error.
CORE_SOURCES_FILE = src/core_sources.txt
UNIT_SUITES_FILE = test/unit_suites.txt
SLOW_SUITES_FILE = test/slow_suites.txt

# Core objects without main.c or host.c (no SDL), shared by the test runner. The
# drive is included so the drive suite links; the Lorenz runner does not call it.
CORE_SRC := $(strip $(file < $(CORE_SOURCES_FILE)))
ifeq ($(CORE_SRC),)
$(error $(CORE_SOURCES_FILE) is missing or empty)
endif
# Every src header, a prerequisite of each rule that compiles src/*.c. The recipes
# are single-shot, so a header edit rebuilds the whole artifact rather than leaving
# it stale. test/test.h stays a separate explicit prerequisite of the test rules.
HEADERS = $(wildcard src/*.h)
TEST_SRC = test/runner.c
TEST_BIN = build/lorenz-runner
LORENZ_GATE = build/lorenz-gate
LORENZ_BASELINE = test/lorenz_baseline.txt

# One durable unit-test binary per suite.
UNIT_TESTS := $(strip $(file < $(UNIT_SUITES_FILE)))
ifeq ($(UNIT_TESTS),)
$(error $(UNIT_SUITES_FILE) is missing or empty)
endif
UNIT_BINS = $(addprefix build/test-,$(UNIT_TESTS))

# Suites with a slow group: `make test` passes them "fast", `make test-slow` "slow".
SLOW_SUITES := $(strip $(file < $(SLOW_SUITES_FILE)))
ifeq ($(SLOW_SUITES),)
$(error $(SLOW_SUITES_FILE) is missing or empty)
endif
ifneq ($(filter-out $(UNIT_TESTS),$(SLOW_SUITES)),)
$(error $(SLOW_SUITES_FILE) names suites not in $(UNIT_SUITES_FILE): $(filter-out $(UNIT_TESTS),$(SLOW_SUITES)))
endif

all: $(BIN)

$(BIN): $(SRC) $(HEADERS)
	@command -v sdl2-config >/dev/null 2>&1 || { \
	  echo "error: SDL2 not found. Install it (e.g. sudo apt install libsdl2-dev)."; \
	  echo "The headless test runner still builds: make test"; exit 1; }
	@mkdir -p build
	$(CC) $(CFLAGS) $(SDL_CFLAGS) $(SRC) -o $(BIN) $(SDL_LIBS)

$(TEST_BIN): $(TEST_SRC) $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(LORENZ_CFLAGS) -Isrc $(TEST_SRC) $(CORE_SRC) -o $(TEST_BIN)

$(LORENZ_GATE): test/lorenz_gate.c test/lorenz_gate.h
	@mkdir -p build
	$(CC) $(CSTD) $(WARN) $(OPT) -Itest test/lorenz_gate.c -o $(LORENZ_GATE)

build/test-lorenz_gate: test/lorenz_gate_test.c test/lorenz_gate.h test/test.h $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(CFLAGS) -Isrc -Itest $< $(CORE_SRC) -o $@

build/test-debug: test/debug_test.c test/test.h $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(CSTD) $(WARN) $(OPT) -DDEBUG_TOOLS=1 -Isrc -Itest $< $(CORE_SRC) -o $@

build/test-%: test/%_test.c test/test.h $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(CFLAGS) -Isrc -Itest $< $(CORE_SRC) -o $@

# Three test targets, split by speed. `make test` is the fast inner loop (seconds):
# every unit suite, with only the fast group of each suite in test/slow_suites.txt.
# `make test-slow` runs their slow groups (DOS/serial integration, a few minutes).
# `make test-cpu` runs the Wolfgang Lorenz CPU-conformance suite (about 10 minutes).
# The union of test + test-slow is the full unit suite; test-cpu is separate (the
# Lorenz count is reported inline, not folded into that total).
SLOW_BINS = $(addprefix build/test-,$(SLOW_SUITES))

test: $(UNIT_BINS)
	@rc=0; crashed=0; crashlist=""; failed=0; faillist=""; nochecks=0; nclist=""; : > build/test.log; \
	for t in $(UNIT_BINS); do \
	  arg=""; case " $(SLOW_SUITES) " in *" $${t##*/test-} "*) arg=fast;; esac; \
	  if ./$$t $$arg >> build/test.log 2>&1; then :; else \
	    ec=$$?; rc=1; \
	    if [ $$ec -eq 2 ]; then nochecks=$$((nochecks+1)); nclist="$$nclist $${t##*/}"; \
	    elif [ $$ec -eq 1 ]; then failed=$$((failed+1)); faillist="$$faillist $${t##*/}(exit1)"; \
	      echo "*** SUITE FAILED: $${t##*/} completed with failed assertions (counted) ***" \
	        >> build/test.log; \
	    else \
	      crashed=$$((crashed+1)); crashlist="$$crashlist $${t##*/}(exit$$ec)"; \
	      echo "*** SUITE CRASHED: $${t##*/} exited $$ec, its assertions are UNCOUNTED ***" \
	        >> build/test.log; \
	    fi; \
	  fi; \
	done; \
	echo "======== unit tests ========"; cat build/test.log; \
	echo "======== summary ========"; \
	awk '/passed,/{p+=$$2; f+=$$4; s+=$$6} \
	     END{printf "TOTAL: %d passed, %d failed, %d skipped (fast suites; run make test-slow and make test-cpu for the rest)\n",p,f,s}' build/test.log; \
	if [ $$failed -ne 0 ]; then echo "FAILED SUITES ($$failed):$$faillist"; fi; \
	if [ $$crashed -ne 0 ]; then echo "CRASHED SUITES ($$crashed):$$crashlist"; fi; \
	if [ $$nochecks -ne 0 ]; then echo "SUITES THAT RAN NO CHECKS ($$nochecks):$$nclist"; fi; \
	if [ $$failed -ne 0 ] || [ $$crashed -ne 0 ]; then echo "RESULT: FAILURES"; exit 1; fi; \
	if [ $$nochecks -ne 0 ]; then echo "RESULT: no checks ran, nothing was verified"; exit 1; fi; \
	echo "RESULT: all fast unit suites passed"

# Wolfgang Lorenz 6502/6510 CPU-conformance suite. Slow (about 10 minutes); kept out
# of the fast `make test` loop. The runner emits one canonical result on stdout; the C
# gate parses it strictly and compares it to the checked-in baseline. A failing runner
# (nonzero exit) or a frontier that does not match the baseline fails this target.
test-cpu: $(TEST_BIN) $(LORENZ_GATE)
	@echo "======== lorenz (CPU conformance) ========"; \
	out=build/lorenz-result.txt; \
	./$(TEST_BIN) > $$out 2>/dev/null; rc=$$?; \
	if ./$(LORENZ_GATE) $(LORENZ_BASELINE) < $$out; then :; else \
	  echo "FAIL: lorenz gate rejected the run"; cat $$out; rm -f $$out; exit 1; fi; \
	if [ $$rc -ne 0 ]; then \
	  echo "FAIL: lorenz runner exited $$rc (harness failure)"; rm -f $$out; exit 1; fi; \
	echo "RESULT: lorenz frontier matches baseline:"; grep '^LORENZ_RESULT ' $$out; rm -f $$out

# Slow integration group: DOS format, LOAD/SAVE/NEW, near-full BAM, writeback,
# and full IEC serial transactions. Same crash-visible aggregation as `make test`.
test-slow: $(SLOW_BINS)
	@rc=0; crashed=0; crashlist=""; failed=0; faillist=""; nochecks=0; nclist=""; : > build/test-slow.log; \
	for t in $(SLOW_BINS); do \
	  if ./$$t slow >> build/test-slow.log 2>&1; then :; else \
	    ec=$$?; rc=1; \
	    if [ $$ec -eq 2 ]; then nochecks=$$((nochecks+1)); nclist="$$nclist $${t##*/}"; \
	    elif [ $$ec -eq 1 ]; then failed=$$((failed+1)); faillist="$$faillist $${t##*/}(exit1)"; \
	      echo "*** SUITE FAILED: $${t##*/} completed with failed assertions (counted) ***" \
	        >> build/test-slow.log; \
	    else \
	      crashed=$$((crashed+1)); crashlist="$$crashlist $${t##*/}(exit$$ec)"; \
	      echo "*** SUITE CRASHED: $${t##*/} exited $$ec, its assertions are UNCOUNTED ***" \
	        >> build/test-slow.log; \
	    fi; \
	  fi; \
	done; \
	echo "======== slow integration tests ========"; cat build/test-slow.log; \
	echo "======== summary ========"; \
	awk '/passed,/{p+=$$2; f+=$$4; s+=$$6} \
	     END{printf "TOTAL: %d passed, %d failed, %d skipped (slow suites only)\n",p,f,s}' build/test-slow.log; \
	if [ $$failed -ne 0 ]; then echo "FAILED SUITES ($$failed):$$faillist"; fi; \
	if [ $$crashed -ne 0 ]; then echo "CRASHED SUITES ($$crashed):$$crashlist"; fi; \
	if [ $$nochecks -ne 0 ]; then echo "SUITES THAT RAN NO CHECKS ($$nochecks):$$nclist"; fi; \
	if [ $$failed -ne 0 ] || [ $$crashed -ne 0 ]; then echo "RESULT: FAILURES"; exit 1; fi; \
	if [ $$nochecks -ne 0 ]; then echo "RESULT: no checks ran, nothing was verified"; exit 1; fi; \
	echo "RESULT: all slow suites passed"

# Sanitizer build: run the unit suites under AddressSanitizer and
# UndefinedBehaviorSanitizer. The vic suite boots the real KERNAL for 200 frames,
# so this run exercises CPU, VIC, SID, CIA and memory together as well as the unit
# checks. A finding fails the run (UBSan halts, ASAN reports leaks). This target is
# deliberate and slow; the normal `make test` stays fast and unsanitized.
# Lorenz is not run here: under the sanitizers it is far too slow to finish in a
# reasonable time. Run it unsanitized with `make test`.
ASAN_FLAGS = -fsanitize=address,undefined -fno-omit-frame-pointer -g
ASAN_BINS = $(addprefix build/asan-test-,$(UNIT_TESTS))

build/asan-test-debug: test/debug_test.c test/test.h $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(CSTD) $(WARN) -O1 $(ASAN_FLAGS) -DDEBUG_TOOLS=1 -Isrc -Itest $< $(CORE_SRC) -o $@

build/asan-test-%: test/%_test.c test/test.h $(CORE_SRC) $(CORE_SOURCES_FILE) $(HEADERS)
	@mkdir -p build
	$(CC) $(CSTD) $(WARN) -O1 $(ASAN_FLAGS) -Isrc -Itest $< $(CORE_SRC) -o $@

test-asan: $(ASAN_BINS)
	@rc=0; nochecks=0; \
	export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1; \
	export ASAN_OPTIONS=detect_leaks=1; \
	for t in $(ASAN_BINS); do \
	  echo "======== $$t ========"; \
	  if ./$$t; then :; else ec=$$?; rc=1; \
	    if [ $$ec -eq 2 ]; then nochecks=1; echo "NO CHECKS RAN in $$t, nothing was verified"; \
	    else echo "SANITIZER FINDING in $$t"; fi; \
	  fi; \
	done; \
	if command -v sdl2-config >/dev/null 2>&1; then \
	  echo "======== host smoke (SDL dummy drivers) ========"; \
	  $(CC) $(CSTD) $(WARN) -O1 $(ASAN_FLAGS) -Isrc -Itest $(SDL_CFLAGS) \
	    test/host_smoke.c src/host.c $(CORE_SRC) -o build/asan-host-smoke $(SDL_LIBS); \
	  if SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy ./build/asan-host-smoke; then \
	    echo "host adapter: no findings"; else rc=1; echo "SANITIZER FINDING in host smoke"; fi; \
	fi; \
	if [ $$rc -ne 0 ]; then \
	  if [ $$nochecks -eq 1 ]; then echo "RESULT: a suite ran no checks, nothing was verified"; \
	  else echo "RESULT: sanitizer findings, see above"; fi; exit 1; fi; \
	echo "RESULT: no sanitizer findings in the unit suites (incl. the KERNAL boot and host smoke)"

# Line-coverage report (gcov; gcovr/lcov not required). Instruments the core once
# so every suite in test/unit_suites.txt accumulates into one profile, plus a
# headless full-machine run for main.c and host.c. The debug suite needs the bus
# hooks, so it links a second core built with DEBUG_TOOLS=1, as in `make test`, and
# its debug.c coverage is reported on a line of its own. A compile or link failure
# stops the target. A suite or the headless run that exits non-zero is reported with
# its exit status, the full report is still printed, and the target then exits
# non-zero. Without SDL the headless run is reported as skipped, which does not fail
# the target. The Lorenz runner is
# NOT included: under coverage instrumentation it is too slow to finish in a usable
# time, so cpu6502 coverage here reflects the unit suites and the KERNAL boot only,
# not the far larger opcode coverage Lorenz exercises in `make test`.
COV_DIR = build/cov
COV_DBG_DIR = build/cov/dbg
COV_FULL_DIR = build/cov-full
COV_CFLAGS = -std=c11 --coverage -O0 -g

coverage:
	@command -v gcov >/dev/null 2>&1 || { \
	  echo "gcov not installed. It ships with gcc: apt install gcc"; exit 1; }
	@rm -rf $(COV_DIR) $(COV_FULL_DIR); mkdir -p $(COV_DIR) $(COV_DBG_DIR) $(COV_FULL_DIR)
	@for f in $(CORE_SRC); do o=$$(basename $$f .c).o; \
	  $(CC) $(COV_CFLAGS) -Isrc -c $$f -o $(COV_DIR)/$$o || exit 1; \
	  $(CC) $(COV_CFLAGS) -DDEBUG_TOOLS=1 -Isrc -c $$f -o $(COV_DBG_DIR)/$$o || exit 1; \
	done
	@echo "======== unit suites under coverage ========"
	@for t in $(UNIT_TESTS); do \
	  objs=$(COV_DIR); defs=; \
	  if [ $$t = debug ]; then objs=$(COV_DBG_DIR); defs=-DDEBUG_TOOLS=1; fi; \
	  $(CC) $(COV_CFLAGS) $$defs -Isrc -Itest test/$$t\_test.c $$objs/*.o -o $(COV_DIR)/cov-$$t \
	    || { echo "FAIL: coverage build of suite $$t did not link"; exit 1; }; \
	  ./$(COV_DIR)/cov-$$t > $(COV_DIR)/$$t.log 2>&1; ec=$$?; \
	  s=$$(grep "^$$t: .* passed," $(COV_DIR)/$$t.log | tail -1); \
	  printf "  %-12s exit %d  %s\n" "$$t" $$ec "$${s:-no summary line}"; \
	  if [ $$ec -ne 0 ]; then echo $$t >> $(COV_DIR)/failed-suites; fi; \
	done
	@if command -v sdl2-config >/dev/null 2>&1; then \
	  for f in $$(ls src/*.c | xargs -n1 basename | sed 's/\.c$$//'); do \
	    $(CC) $(COV_CFLAGS) -Isrc $(SDL_CFLAGS) -c src/$$f.c -o $(COV_FULL_DIR)/$$f.o || exit 1; done; \
	  $(CC) $(COV_CFLAGS) $(COV_FULL_DIR)/*.o -o $(COV_FULL_DIR)/cov-c64 $(SDL_LIBS) \
	    || { echo "FAIL: coverage build of the emulator did not link"; exit 1; }; \
	  ./$(COV_FULL_DIR)/cov-c64 --headless >/dev/null 2>&1; ec=$$?; \
	  printf "  %-12s exit %d\n" "headless run" $$ec; \
	  if [ $$ec -ne 0 ]; then echo headless-run >> $(COV_DIR)/failed-suites; fi; \
	else \
	  printf "  %-12s skipped, SDL not available\n" "headless run"; \
	fi
	@echo "======== line coverage (gcov) ========"
	@for f in $(CORE_SRC); do \
	  l=$$(gcov -n -o $(COV_DIR) $$f 2>/dev/null | grep "Lines executed" | head -1); \
	  printf "  %-11s %s\n" "$${f#src/}" "$${l:-no data}"; done
	@l=$$(gcov -n -o $(COV_DBG_DIR) src/debug.c 2>/dev/null | grep "Lines executed" | head -1); \
	  printf "  %-11s %s (DEBUG_TOOLS build, debug suite)\n" "debug.c" "$${l:-no data}"
	@for f in main host; do \
	  l=$$(gcov -n -o $(COV_FULL_DIR) src/$$f.c 2>/dev/null | grep "Lines executed" | head -1); \
	  printf "  %-11s %s\n" "$$f.c" "$${l:-no data (SDL not available)}"; done
	@echo "note: coverage is what the tests execute, not proof of correctness."
	@if [ -s $(COV_DIR)/failed-suites ]; then \
	  echo "FAIL: suites that exited non-zero under coverage: $$(tr '\n' ' ' < $(COV_DIR)/failed-suites)"; \
	  exit 1; fi

# Bounded memory check under Valgrind: the headless run boots the KERNAL to READY,
# attaches the 1541, and steps it to its idle loop, exercising CPU, VIC, SID, CIA,
# memory and the drive together. Valgrind sees leaks, invalid accesses, and
# uninitialised reads that AddressSanitizer does not. Requires valgrind and the
# ROMs. Findings are reported, not fixed.
valgrind: $(BIN)
	@command -v valgrind >/dev/null 2>&1 || { \
	  echo "valgrind not installed: apt install valgrind"; exit 1; }
	valgrind --leak-check=full --show-leak-kinds=definite,indirect,possible \
	  --track-origins=yes --error-exitcode=1 ./$(BIN) --headless

# Fuzz the .d64 mount path (the only untrusted-input parser) with libFuzzer under
# ASan+UBSan. A blank valid image seeds the corpus so mutations explore content at
# the right size, not just the reject path. FUZZ_TIME bounds the run. Findings are
# real defects: they are reported, not fixed silently. Requires clang.
FUZZ_TIME ?= 60
fuzz:
	@command -v clang >/dev/null 2>&1 || { \
	  echo "clang (with libFuzzer) required: apt install clang"; exit 1; }
	@mkdir -p build/fuzz-corpus
	@head -c 174848 /dev/zero > build/fuzz-corpus/blank.d64
	clang $(CSTD) $(WARN) -g -O1 -fsanitize=fuzzer,address,undefined \
	  -Isrc test/fuzz_d64.c src/disk.c src/fileio.c -o build/fuzz-d64
	./build/fuzz-d64 -max_total_time=$(FUZZ_TIME) -print_final_stats=1 build/fuzz-corpus

clean:
	rm -rf build

.PHONY: all clean test test-slow test-cpu test-asan coverage valgrind fuzz
