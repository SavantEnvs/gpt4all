// Known-answer functional checks of the gpt4all backend C API (libllmodel + the cpu implementation).
// Prints "PASS <name>" / "FAIL <name>: <why>" per check; mayhem/test.sh counts them.
// Usage: llmodel_selftest <vocab-only llama-spm gguf>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "../harnesses/common.h"

static int g_fail = 0;
static void check(bool ok, const char *name, const std::string &why = "")
{
    if (ok) printf("PASS %s\n", name);
    else { printf("FAIL %s: %s\n", name, why.c_str()); g_fail++; }
}

static std::vector<uint8_t> slurp(const char *p)
{
    std::ifstream f(p, std::ios::binary);
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "usage: %s model.gguf\n", argv[0]); return 2; }
    gpt4all_set_impl_path();
    std::vector<uint8_t> gguf = slurp(argv[1]);
    check(gguf.size() > 1024, "read_model_file");

    // 1) a valid llama GGUF is recognised and gets a cpu implementation
    const char *err = nullptr;
    llmodel_model m = llmodel_model_create2(argv[1], "cpu", &err);
    check(m != nullptr, "create2_valid_gguf", err ? err : "null model");
    if (m) {
        // memory estimate from the GGUF header: a vocab-only file declares no layers -> 0
        size_t mem64 = llmodel_required_mem(m, argv[1], 64, 0);
        size_t mem2k = llmodel_required_mem(m, argv[1], 2048, 0);
        printf("INFO required_mem n_ctx=64: %zu, n_ctx=2048: %zu\n", mem64, mem2k);
        check(mem64 == 0 && mem2k == 0, "required_mem_vocab_only_is_zero",
              std::to_string(mem64) + " / " + std::to_string(mem2k));
        check(!llmodel_isModelLoaded(m), "not_loaded_before_load");
        // vocab-only file: no tensors, so loading must fail cleanly rather than "succeed"
        check(!llmodel_loadModel(m, argv[1], 64, 0), "load_vocab_only_fails");
        check(!llmodel_isModelLoaded(m), "not_loaded_after_failed_load");
        llmodel_model_destroy(m);
    }

    // 2) a file that is not GGUF is rejected with the documented error
    const uint8_t junk[] = "this is definitely not a model file";
    std::string jp = gpt4all_write_tmp(junk, sizeof junk, ".gguf");
    err = nullptr;
    m = llmodel_model_create2(jp.c_str(), "cpu", &err);
    check(m == nullptr, "create2_rejects_non_gguf");
    check(err && strstr(err, "Unsupported file format"), "create2_error_message", err ? err : "(null)");
    if (m) llmodel_model_destroy(m);
    unlink(jp.c_str());

    // 3) a GGUF truncated inside its metadata is rejected, not loaded
    std::string tp = gpt4all_write_tmp(gguf.data(), 64, ".gguf");
    err = nullptr;
    m = llmodel_model_create2(tp.c_str(), "cpu", &err);
    check(m == nullptr, "create2_rejects_truncated_gguf");
    if (m) llmodel_model_destroy(m);
    unlink(tp.c_str());

    // 4) unknown backend name is an error
    err = nullptr;
    m = llmodel_model_create2(argv[1], "no-such-backend", &err);
    check(m == nullptr && err != nullptr, "create2_rejects_unknown_backend", err ? err : "(null)");
    if (m) llmodel_model_destroy(m);

    // 5) the search path round-trips
    const char *sp = llmodel_get_implementation_search_path();
    check(sp && strlen(sp) > 0 && sp[0] == '/', "search_path_set", sp ? sp : "(null)");

    printf("SUMMARY failed=%d\n", g_fail);
    return g_fail ? 1 : 0;
}
