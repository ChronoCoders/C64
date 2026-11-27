// Fixtures for the strict Lorenz CPU gate (test/lorenz_gate.h), in three layers:
// parser integrity, baseline integrity, and semantic comparison. These exercise the
// same parser and decision the gate binary uses, so a fixture that passes here pins the
// behavior the gate ships.
#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "test.h"
#include "lorenz_gate.h"

#if defined(__unix__) || defined(__APPLE__)
#include <sys/stat.h>
#define LG_POSIX 1
#else
#define LG_POSIX 0
#endif

#define GOOD_LINE \
    "LORENZ_RESULT passed=236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n"

// A fixture that was not written fails here, so no check after it can pass on a
// missing or partial file.
static void write_file(const char *path, const char *content) {
    FILE *f = fopen(path, "wb");
    bool ok = f != NULL;
    if (ok) {
        ok = fputs(content, f) != EOF;
        ok = fclose(f) == 0 && ok;
    }
    CHECK(ok, "fixture file is written");
}

#if LG_POSIX
// The unreadable-baseline check needs a file that exists and cannot be read. chmod 0
// does not stop root from reading. A failed fixture write leaves no file, so chmod
// fails. An open that fails for any reason but EACCES (no free file descriptor, for
// one) would let the gate reject the baseline for a different reason. Only EACCES on
// open proves the precondition. Returns NULL when it holds, otherwise why it does not.
static const char *unreadable_precondition(const char *path) {
    if (chmod(path, 0) != 0) {
        return "chmod 0 failed on the fixture file";
    }
    FILE *f = fopen(path, "rb");
    if (f != NULL) {
        return fclose(f) == 0 ? "chmod 0 left the file readable (running as root?)"
                              : "chmod 0 left the file readable, and closing it failed";
    }
    if (errno != EACCES) {
        return "opening the fixture failed for a reason other than permission";
    }
    return NULL;
}
#endif

static void test_parser_integrity(void) {
    LgResult r;
    CHECK_EQ(lg_parse(GOOD_LINE, &r), LG_PARSE_OK, "well-formed canonical line parses");
    CHECK_EQ((long long)r.passed, 236, "parsed passed value");
    CHECK(strcmp(r.last, "TRAP15") == 0, "parsed last value");
    CHECK(strcmp(r.stop_reason, "NO_PROGRESS") == 0, "parsed stop_reason value");
    CHECK(strcmp(r.stop_test, "TRAP16") == 0, "parsed stop_test value");

    CHECK_EQ(lg_parse("Tests passed: 236\nStopped in test x\n", &r), LG_PARSE_NONE,
             "no canonical line is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed=1 last=A stop_reason=JAM stop_test=B\n"
                      "LORENZ_RESULT passed=2 last=A stop_reason=JAM stop_test=B\n", &r),
             LG_PARSE_DUP_LINE, "duplicate canonical line is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed 236 last=A stop_reason=JAM stop_test=B\n", &r),
             LG_PARSE_MALFORMED, "token without = is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT  passed=236 last=A stop_reason=JAM stop_test=B\n", &r),
             LG_PARSE_MALFORMED, "double space is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed=236 last=A stop_reason=JAM\n", &r),
             LG_PARSE_MISSING_FIELD, "missing field is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed=236 last=A stop_reason=JAM stop_test=B extra=Z\n", &r),
             LG_PARSE_UNKNOWN_FIELD, "unknown extra field is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed=236 passed=5 last=A stop_reason=JAM stop_test=B\n", &r),
             LG_PARSE_DUP_FIELD, "duplicate field is rejected");
    CHECK_EQ(lg_parse("LORENZ_RESULT passed=twelve last=A stop_reason=JAM stop_test=B\n", &r),
             LG_PARSE_BAD_PASSED, "non-numeric passed is rejected");
}

static void test_baseline_integrity(void) {
    CHECK_EQ(lg_decide(GOOD_LINE, "build/lg_no_such_baseline_qa001.txt"),
             LG_BAD_BASELINE, "missing baseline fails");

    const char *malformed = "build/lg_malformed_baseline_qa001.txt";
    write_file(malformed, "this is not a canonical result line\n");
    CHECK_EQ(lg_decide(GOOD_LINE, malformed), LG_BAD_BASELINE, "malformed baseline fails");
    CHECK(remove(malformed) == 0, "malformed fixture is removed");

#if LG_POSIX
    const char *unreadable = "build/lg_unreadable_baseline_qa001.txt";
    write_file(unreadable, GOOD_LINE);
    const char *why_not = unreadable_precondition(unreadable);
    if (why_not != NULL) {
        SKIP("unreadable baseline fails", why_not);
    } else {
        CHECK_EQ(lg_decide(GOOD_LINE, unreadable), LG_BAD_BASELINE, "unreadable baseline fails");
    }
    CHECK(chmod(unreadable, 0600) == 0, "unreadable fixture regains its permissions");
    CHECK(remove(unreadable) == 0, "unreadable fixture is removed");
#else
    SKIP("unreadable baseline fails", "needs POSIX chmod to remove read permission");
#endif
}

static void test_semantic(void) {
    const char *baseline = "build/lg_baseline_qa001.txt";
    write_file(baseline, GOOD_LINE);

    CHECK_EQ(lg_decide(GOOD_LINE, baseline), LG_OK, "exact four-field match passes");
    CHECK_EQ(lg_decide("LORENZ_RESULT passed=235 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n",
                       baseline), LG_MISMATCH, "wrong passed fails");
    CHECK_EQ(lg_decide("LORENZ_RESULT passed=236 last=TRAP14 stop_reason=NO_PROGRESS stop_test=TRAP16\n",
                       baseline), LG_MISMATCH, "wrong last fails");
    CHECK_EQ(lg_decide("LORENZ_RESULT passed=236 last=TRAP15 stop_reason=JAM stop_test=TRAP16\n",
                       baseline), LG_MISMATCH, "wrong stop_reason fails");
    CHECK_EQ(lg_decide("LORENZ_RESULT passed=236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP17\n",
                       baseline), LG_MISMATCH, "wrong stop_test fails");
    CHECK_EQ(lg_decide("LORENZ_RESULT passed=300 last=TRAP20 stop_reason=END_MARKER stop_test=TRAP20\n",
                       baseline), LG_MISMATCH, "advanced frontier fails until baseline is updated");
    CHECK_EQ(lg_decide("Tests passed: 236\nno canonical line here\n", baseline), LG_BAD_RESULT,
             "runner output with no canonical line fails");
    CHECK(remove(baseline) == 0, "semantic baseline fixture is removed");
}

// QA-001 strict-parser gaps: falsification controls. Each anomalous line is measured
// against the documented canonical contract (leading/trailing space is malformed; passed
// is plain decimal). Parse outcome and gate decision are asserted separately so a
// malformed-but-accepted line is distinguished from one rejected by semantic mismatch.
static void test_parser_gaps(void) {
    const char *baseline = "build/lg_gaps_baseline_qa001.txt";
    write_file(baseline, GOOD_LINE);
    LgResult r;

    CHECK_EQ(lg_parse(GOOD_LINE, &r), LG_PARSE_OK, "positive control: clean line parses");
    CHECK_EQ(lg_decide(GOOD_LINE, baseline), LG_OK, "positive control: clean line accepted");

    // Gap 1: one trailing space after the last token. Contract: trailing space malformed.
    const char *trail =
        "LORENZ_RESULT passed=236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16 \n";
    CHECK_EQ(lg_parse(trail, &r), LG_PARSE_MALFORMED, "trailing space is malformed (parse)");
    CHECK_EQ(lg_decide(trail, baseline), LG_BAD_RESULT, "trailing space is rejected (decide)");

    // Leading space before LORENZ_RESULT. Contract: leading space malformed.
    const char *lead =
        " LORENZ_RESULT passed=236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n";
    CHECK_EQ(lg_parse(lead, &r), LG_PARSE_NONE, "leading space not recognized as canonical (parse)");
    CHECK_EQ(lg_decide(lead, baseline), LG_BAD_RESULT, "leading space is rejected (decide)");

    // Gap 2a: passed=+236. Contract: passed is plain decimal, so a leading sign is malformed.
    const char *plus =
        "LORENZ_RESULT passed=+236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n";
    CHECK_EQ(lg_parse(plus, &r), LG_PARSE_BAD_PASSED, "passed=+236 is not plain decimal (parse)");
    CHECK_EQ(lg_decide(plus, baseline), LG_BAD_RESULT, "passed=+236 is rejected (decide)");

    // Gap 2b: passed=-1. A leading sign is not plain decimal, so it is rejected as a bad
    // passed value at parse and BAD_RESULT at the gate, not admitted and then caught only by
    // value mismatch as it was before the digit-only fix.
    const char *neg =
        "LORENZ_RESULT passed=-1 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n";
    CHECK_EQ(lg_parse(neg, &r), LG_PARSE_BAD_PASSED, "passed=-1 is not plain decimal (parse)");
    CHECK_EQ(lg_decide(neg, baseline), LG_BAD_RESULT, "passed=-1 rejected as malformed passed (decide)");

    // Gap 3: leading whitespace in the passed value. The tokenizer splits only on 0x20, so a
    // value may begin with a tab; strtoul then skips it. Contract: plain decimal.
    const char *tab =
        "LORENZ_RESULT passed=\t236 last=TRAP15 stop_reason=NO_PROGRESS stop_test=TRAP16\n";
    CHECK_EQ(lg_parse(tab, &r), LG_PARSE_BAD_PASSED, "passed=<tab>236 is not plain decimal (parse)");
    CHECK_EQ(lg_decide(tab, baseline), LG_BAD_RESULT, "passed=<tab>236 is rejected (decide)");

    CHECK(remove(baseline) == 0, "parser-gaps baseline fixture is removed");
}

// passed is a plain decimal that must fit unsigned long. The parser clears errno before
// strtoul and rejects an out-of-range value (ERANGE) as a bad passed rather than
// accepting the saturated ULONG_MAX. Values are built at runtime so no width-dependent
// literal is baked in.
static void test_passed_range(void) {
    char max_val[64];
    char overflow_val[80];
    int n = snprintf(max_val, sizeof max_val, "%lu", ULONG_MAX);
    CHECK(n > 0 && (size_t)n < sizeof max_val, "ULONG_MAX text fits its buffer");
    n = snprintf(overflow_val, sizeof overflow_val, "%s0", max_val);
    CHECK(n > 0 && (size_t)n < sizeof overflow_val, "overflow text fits its buffer");

    char line_max[160];
    char line_over[160];
    n = snprintf(line_max, sizeof line_max,
                 "LORENZ_RESULT passed=%s last=A stop_reason=JAM stop_test=B\n",
                 max_val);
    CHECK(n > 0 && (size_t)n < sizeof line_max, "ULONG_MAX line fits its buffer");
    n = snprintf(line_over, sizeof line_over,
                 "LORENZ_RESULT passed=%s last=A stop_reason=JAM stop_test=B\n",
                 overflow_val);
    CHECK(n > 0 && (size_t)n < sizeof line_over, "overflow line fits its buffer");

    LgResult r;
    memset(&r, 0, sizeof r);
    CHECK_EQ(lg_parse(line_max, &r), LG_PARSE_OK, "passed=ULONG_MAX parses OK (exact maximum)");
    CHECK_EQ(r.passed, ULONG_MAX, "passed=ULONG_MAX yields ULONG_MAX");

    memset(&r, 0, sizeof r);
    CHECK_EQ(lg_parse(line_over, &r), LG_PARSE_BAD_PASSED, "an out-of-range passed value is rejected");

    memset(&r, 0, sizeof r);
    errno = ERANGE;
    CHECK_EQ(lg_parse(line_max, &r), LG_PARSE_OK, "passed=ULONG_MAX parses OK with errno pre-set to ERANGE");
    CHECK_EQ(r.passed, ULONG_MAX, "passed=ULONG_MAX yields ULONG_MAX with a stale errno");
}

int main(void) {
    TEST_BEGIN("lorenz_gate");
    test_parser_integrity();
    test_baseline_integrity();
    test_semantic();
    test_parser_gaps();
    test_passed_range();
    return TEST_SUMMARY("lorenz_gate");
}
