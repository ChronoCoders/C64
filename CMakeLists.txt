# Cross-platform build for the C64 emulator. Mirrors the Makefile: a no-SDL
# emulation core, an SDL2 GUI binary, the Lorenz runner, and the unit suites.
# The Makefile stays the canonical Linux dev build; this is the portable path
# for Linux and Windows (MSYS2 MinGW64), where sdl2-config and the POSIX-shell
# recipes do not apply.
#
#   cmake -B build && cmake --build build          # core + GUI (if SDL2) + tests
#   ctest --test-dir build                          # every group, each once
#   ctest --test-dir build -LE slow                 # unit suites, fast groups only
#   ctest --test-dir build -L slow                  # the slow integration groups
#
cmake_minimum_required(VERSION 3.16)
project(c64 LANGUAGES C)

# Strict C11, no compiler extensions: matches -std=c11 (not gnu11). The core uses
# no GCC extensions, so the standard build is portable, not gcc-locked.
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

# Default to an optimised build when the generator is single-config.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

# Release matches the Makefile's release build: -O2, and no -DNDEBUG, so the assert
# on the snapshot commit pass (src/snapshot.c) stays live in ctest and the shipped
# binary. CMake's gcc default is "-O3 -DNDEBUG"; FORCE replaces it in build trees
# configured before this line existed.
set(CMAKE_C_FLAGS_RELEASE "-O2" CACHE STRING
  "Release flags, as the Makefile's MODE=release" FORCE)

option(C64_WERROR "Treat warnings as errors (project policy is zero warnings)" ON)
option(C64_BUILD_TESTS "Build the unit suites and the Lorenz runner" ON)
option(C64_DEBUG_TOOLS "Compile the bus-watchpoint / snapshot hooks in src/debug.c" OFF)

# gcc on Linux, MinGW-w64 gcc on Windows: same flags. -Werror can trip on a newer
# gcc emitting a warning the code was never checked against; flip -DC64_WERROR=OFF
# while porting, then clean the warnings and turn it back on.
add_compile_options(-Wall -Wextra)
if(C64_WERROR)
  add_compile_options(-Werror)
endif()

# The core source list, the unit suite list and the slow suite list each live in one
# tracked file, read by this file and by the Makefile, so the two builds cannot drift
# apart. Editing any of them re-runs configure. Blank lines are ignored, as the
# Makefile ignores them; an entry with inner whitespace would split into two words
# there, so it is rejected here.
function(c64_read_list path out)
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${path})
  file(STRINGS ${path} entries REGEX "[^ \t\r]")
  if(NOT entries)
    message(FATAL_ERROR "${path} lists nothing")
  endif()
  foreach(e IN LISTS entries)
    if(e MATCHES "[ \t]")
      message(FATAL_ERROR "${path}: entry '${e}' contains whitespace")
    endif()
  endforeach()
  set(${out} ${entries} PARENT_SCOPE)
endfunction()

# The emulation core: no SDL, no OS calls. Shared by the GUI binary and every
# test. This is the portable heart; only the pieces below touch a platform.
c64_read_list(${CMAKE_SOURCE_DIR}/src/core_sources.txt CORE_SOURCES)

add_library(c64core STATIC ${CORE_SOURCES})
target_include_directories(c64core PUBLIC src)
if(C64_DEBUG_TOOLS)
  target_compile_definitions(c64core PUBLIC DEBUG_TOOLS=1)
endif()

# SDL2 GUI binary. Optional: if SDL2 is absent the tests still build, matching the
# Makefile's "the headless test runner still builds" behaviour. find_package(SDL2)
# is the portable discovery path (MSYS2 and apt both ship the config package),
# replacing the Linux-only sdl2-config.
find_package(SDL2 QUIET)
if(SDL2_FOUND OR TARGET SDL2::SDL2)
  add_executable(c64 src/main.c src/host.c)
  target_link_libraries(c64 PRIVATE c64core)
  # This program supplies its own main(). SDL_MAIN_HANDLED stops SDL from
  # redefining main / expecting an SDL_main entry, so the same plain main() links
  # on Linux and Windows without linking SDL2main. Note: with this set, SDL wants
  # SDL_SetMainReady() before SDL_Init on some platforms; the call in main.c
  # already handles that on Windows.
  target_compile_definitions(c64 PRIVATE SDL_MAIN_HANDLED)
  if(TARGET SDL2::SDL2)
    target_link_libraries(c64 PRIVATE SDL2::SDL2)
  else()
    target_include_directories(c64 PRIVATE ${SDL2_INCLUDE_DIRS})
    target_link_libraries(c64 PRIVATE ${SDL2_LIBRARIES})
  endif()
  # Windows: place SDL2.dll beside the .exe so it runs from the build tree.
  if(WIN32 AND TARGET SDL2::SDL2)
    add_custom_command(TARGET c64 POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
              $<TARGET_FILE:SDL2::SDL2> $<TARGET_FILE_DIR:c64>)
  endif()
else()
  message(STATUS
    "SDL2 not found: skipping the 'c64' GUI binary; tests still build. "
    "Install SDL2 (apt install libsdl2-dev, or pacman -S mingw-w64-x86_64-SDL2).")
endif()

# Wolfgang Lorenz CPU-conformance runner. Core only, no SDL. Not registered as a
# ctest by default: the suite files live under test/lorenz (gitignored, often
# absent) and the runner exits non-zero when they are missing. Run it directly:
#   ./build/lorenz-runner   (or build/Release/lorenz-runner on multi-config)
add_executable(lorenz-runner test/runner.c)
target_link_libraries(lorenz-runner PRIVATE c64core)
target_include_directories(lorenz-runner PRIVATE src test)

# Note: the Makefile remains the canonical Linux dev gate. The sanitizer, coverage,
# valgrind and fuzz targets (make test-asan / coverage / valgrind / fuzz) stay
# there: they depend on gcc/clang/valgrind tooling with no portable equivalent and
# are not reimplemented here. This file covers the portable build plus two test
# tiers via CTest, the fast groups (make test) and the slow groups (make test-slow).
# The Lorenz tier (make test-cpu) runs only through the Makefile: it needs the
# lorenz-gate binary to check the runner against its baseline, and this file does
# not build lorenz-gate or register that check.
if(C64_BUILD_TESTS)
  enable_testing()

  # The suites read rom/*.rom and write build/*.d64 as paths relative to the repo
  # root (the Makefile runs them from there). Run every test with that working
  # directory and ensure the build/ scratch dir the suites write into exists.
  file(MAKE_DIRECTORY ${CMAKE_SOURCE_DIR}/build)

  # Most suites link the plain core. The debug suite needs the core built with the
  # hooks on, so it links a DEBUG_TOOLS=1 variant (PUBLIC, so the test TU sees the
  # define too), matching the Makefile's dedicated test-debug recipe.
  add_library(c64core_dbg STATIC ${CORE_SOURCES})
  target_include_directories(c64core_dbg PUBLIC src)
  target_compile_definitions(c64core_dbg PUBLIC DEBUG_TOOLS=1)

  c64_read_list(${CMAKE_SOURCE_DIR}/test/unit_suites.txt UNIT_TESTS)
  c64_read_list(${CMAKE_SOURCE_DIR}/test/slow_suites.txt SLOW_SUITES)
  foreach(s IN LISTS SLOW_SUITES)
    if(NOT s IN_LIST UNIT_TESTS)
      message(FATAL_ERROR "test/slow_suites.txt: '${s}' is not in test/unit_suites.txt")
    endif()
  endforeach()

  foreach(t IN LISTS UNIT_TESTS)
    add_executable(test-${t} test/${t}_test.c)
    target_include_directories(test-${t} PRIVATE src test)
    if(t STREQUAL "debug")
      target_link_libraries(test-${t} PRIVATE c64core_dbg)
    else()
      target_link_libraries(test-${t} PRIVATE c64core)
    endif()
    # A suite in test/slow_suites.txt runs every group when given no argument, so
    # its main test takes "fast" and its slow group is registered once, below.
    if(t IN_LIST SLOW_SUITES)
      add_test(NAME ${t} COMMAND test-${t} fast)
    else()
      add_test(NAME ${t} COMMAND test-${t})
    endif()
    # A suite prints "group: slow" when its slow group starts. Every main test
    # fails on that line, set outside the branch above so it still holds when a
    # slow suite is registered without "fast".
    set_tests_properties(${t} PROPERTIES
      FAIL_REGULAR_EXPRESSION "group: slow" WORKING_DIRECTORY ${CMAKE_SOURCE_DIR})
  endforeach()

  foreach(t IN LISTS SLOW_SUITES)
    add_test(NAME ${t}-slow COMMAND test-${t} slow)
    set_tests_properties(${t}-slow PROPERTIES
      LABELS slow WORKING_DIRECTORY ${CMAKE_SOURCE_DIR})
  endforeach()
endif()
