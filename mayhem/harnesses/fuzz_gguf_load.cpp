// Fuzz the gpt4all backend's model-file entry point: a GGUF model file (downloaded or sideloaded by
// the user) handed to the public C API exactly as the chat app / bindings do it:
// llmodel_model_create2 (GGUF magic + general.architecture sniffing, LLModel::Implementation::construct)
// -> llmodel_required_mem -> llmodel_loadModel (llama.cpp GGUF + vocab + tensor loader) ->
// llmodel_count_prompt_tokens / llmodel_model_foreach_special_token.
#include <cstdint>
#include <string>
#include <unistd.h>

#include "common.h"

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
    gpt4all_set_impl_path();
    return 0;
}

static void on_special(const char *, const char *) {}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    std::string path = gpt4all_write_tmp(data, size, ".gguf");
    if (path.empty())
        return 0;

    const char *err = nullptr;
    llmodel_model model = llmodel_model_create2(path.c_str(), "cpu", &err);
    if (model) {
        (void)llmodel_required_mem(model, path.c_str(), 64, 0);
        if (llmodel_loadModel(model, path.c_str(), 64, 0)) {
            const char *perr = nullptr;
            (void)llmodel_count_prompt_tokens(model, "Hello world! <|im_start|>user\n1+1=?", &perr);
            llmodel_model_foreach_special_token(model, on_special);
        }
        llmodel_model_destroy(model);
    }
    unlink(path.c_str());
    return 0;
}
