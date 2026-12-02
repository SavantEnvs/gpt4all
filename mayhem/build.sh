#!/usr/bin/env bash
# mayhem/build.sh — build the gpt4all fuzz harnesses and the functional self-test.
#
# Layout (all under the gitignored mayhem/build/):
#   fuzz/  sanitized + coverage-instrumented gpt4all-backend (libllmodel + the dlopened
#          libllamamodel-mainline-cpu{,-avxonly}.so implementations, llama.cpp included)
#   bin/   fuzz targets, -standalone reproducers and the instrumented .so files beside them
#          (libllmodel finds its implementations via llmodel_set_implementation_search_path)
#   test/  the same backend built with upstream's normal flags, plus llmodel_selftest
# Uses the llama.cpp submodule checked out by CI (actions/checkout submodules: recursive) and the
# header-only minja + nlohmann/json submodules of gpt4all-chat; nothing is fetched.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
B="$SRC/mayhem/build"
BACKEND="$SRC/gpt4all-backend"
[ -f "$BACKEND/deps/llama.cpp-mainline/CMakeLists.txt" ] || {
  echo "gpt4all-backend/deps/llama.cpp-mainline is empty: check out the submodules" >&2; exit 1; }

# Coverage for the fuzzed library code (only when building with a fuzzing engine).
FUZZ_COV=""
case "$LIB_FUZZING_ENGINE" in *fuzzer*) FUZZ_COV="-fsanitize=fuzzer-no-link" ;; esac
TARGETS=(--target llmodel --target llamamodel-mainline-cpu --target llamamodel-mainline-cpu-avxonly)
IMPL_TARGETS=(--target llamamodel-mainline-cpu --target llamamodel-mainline-cpu-avxonly)

# 1) the backend, sanitized + instrumented. CMAKE_BUILD_TYPE=None so only our flags apply (DWARF 3).
#    Upstream compiles src/llmodel_shared.cpp into BOTH libllmodel.so and every dlopened
#    libllamamodel-mainline-*.so, so the LLModel typeinfo is defined twice and ASan aborts at
#    startup with an odr-violation before any input runs. libllmodel.so (dlhandle, the C API
#    wrapper and the implementation loader) is therefore built in its own tree without ASan
#    global-variable instrumentation (-mllvm -asan-globals=0); heap/stack ASan, UBSan and coverage
#    stay on there, and the implementation libraries (llamamodel.cpp + llama.cpp, where the
#    model parsing happens) keep full ASan including globals.
# UBSan pointer-overflow is relaxed for the C sources only (ggml): ggml_graph_nbytes
# (ggml.c incr_ptr_aligned) sizes every compute graph by adding offsets to a NULL pointer, so the
# check fires in llama_new_context_with_model on EVERY valid model and no input could get past
# context creation. ASan still catches real out-of-bounds pointers; C++ (llama.cpp, gpt4all) keeps
# the full UBSan set.
C_RELAX=""
case "$SANITIZER_FLAGS" in *undefined*) C_RELAX="-fno-sanitize=pointer-overflow" ;; esac
backend_tree() {  # dir, extra flags, targets...
  local dir="$1" extra="$2"; shift 2
  cmake -S "$BACKEND" -B "$dir" -DCMAKE_BUILD_TYPE=None \
    -DLLMODEL_KOMPUTE=OFF -DLLMODEL_CUDA=OFF \
    -DCMAKE_C_FLAGS="-O1 $SANITIZER_FLAGS $C_RELAX $FUZZ_COV $DEBUG_FLAGS $extra" \
    -DCMAKE_CXX_FLAGS="-O1 $SANITIZER_FLAGS $FUZZ_COV $DEBUG_FLAGS $extra" \
    -DCMAKE_SHARED_LINKER_FLAGS="$SANITIZER_FLAGS"
  cmake --build "$dir" -j"$MAYHEM_JOBS" "$@"
}
API_EXTRA=""
case "$SANITIZER_FLAGS" in *address*) API_EXTRA="-mllvm -asan-globals=0" ;; esac
backend_tree "$B/fuzz" "" "${IMPL_TARGETS[@]}"
backend_tree "$B/fuzz-api" "$API_EXTRA" --target llmodel

mkdir -p "$B/bin" "$B/obj"
cp -f "$B"/fuzz-api/libllmodel.so* "$B"/fuzz/libllamamodel-mainline-*.so "$B/bin/"

# 2) harnesses: libFuzzer binary + standalone reproducer each
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$B/obj/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/obj/standalone_main.o"
INC_BACKEND=(-I"$BACKEND/include/gpt4all-backend")
LINK_BACKEND=(-L"$B/bin" -lllmodel -Wl,-rpath,'$ORIGIN')
INC_MINJA=(-I"$SRC/gpt4all-chat/deps/minja/include" -I"$SRC/gpt4all-chat/deps/json/include" -I"$SRC/gpt4all-chat/deps/json/include/nlohmann")
build_harness() {  # name, extra args...
  local name="$1"; shift
  $CXX -std=c++20 -O1 $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE \
    "$SRC/mayhem/harnesses/$name.cpp" "$B/obj/lsan_off.o" "$@" -o "$B/bin/$name"
  $CXX -std=c++20 -O1 $SANITIZER_FLAGS $DEBUG_FLAGS \
    "$SRC/mayhem/harnesses/$name.cpp" "$B/obj/standalone_main.o" "$B/obj/lsan_off.o" "$@" \
    -o "$B/bin/$name-standalone"
}
build_harness fuzz_gguf_load "${INC_BACKEND[@]}" "${LINK_BACKEND[@]}"
build_harness fuzz_chat_template "${INC_MINJA[@]}"

# 3) functional self-test against the backend built with upstream's normal (Release) flags
cmake -S "$BACKEND" -B "$B/test" -DCMAKE_BUILD_TYPE=Release \
  -DLLMODEL_KOMPUTE=OFF -DLLMODEL_CUDA=OFF \
  -DCMAKE_C_FLAGS="$COVERAGE_FLAGS" -DCMAKE_CXX_FLAGS="$COVERAGE_FLAGS"
cmake --build "$B/test" -j"$MAYHEM_JOBS" "${TARGETS[@]}"
$CXX -std=c++20 -O2 $COVERAGE_FLAGS "$SRC/mayhem/tests/llmodel_selftest.cpp" "${INC_BACKEND[@]}" \
  -L"$B/test" -lllmodel -Wl,-rpath,'$ORIGIN' -o "$B/test/llmodel_selftest"
