// Fuzz the chat-template engine gpt4all-chat runs on the model-supplied `tokenizer.chat_template`
// (a Jinja template read from the GGUF file, or edited by the user in settings): minja::Parser::parse
// with the options ChatLLM uses (loadJinjaTemplate, gpt4all-chat/src/chatllm.cpp), then render with
// a context shaped like ChatLLM::applyJinjaTemplate (messages, add_generation_prompt, toolList and
// the model's special tokens).
#include <cstdint>
#include <exception>
#include <string>

#include <minja/minja.hpp>
#include <nlohmann/json.hpp>

using json = nlohmann::ordered_json;

static std::shared_ptr<minja::Context> env()
{
    static std::shared_ptr<minja::Context> e = minja::Context::builtins();
    return e;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    std::string source(reinterpret_cast<const char *>(data), size);
    try {
        auto tmpl = minja::Parser::parse(source, { .trim_blocks = true, .lstrip_blocks = true,
                                                   .keep_trailing_newline = false });
        json messages = json::array({
            { { "role", "system" },    { "content", "You are a helpful assistant." } },
            { { "role", "user" },      { "content", "What is 1+1?" } },
            { { "role", "assistant" }, { "content", "2" } },
            { { "role", "user" },      { "content", "Thanks <|im_end|>" } },
        });
        json params = {
            { "messages",              messages },
            { "add_generation_prompt", true     },
            { "toolList",              json::array() },
            { "bos_token",             "<s>"    },
            { "eos_token",             "</s>"   },
        };
        auto ctx = minja::Context::make(minja::Value(params), env());
        (void)tmpl->render(ctx);
    } catch (const std::exception &) {
        // parse/render errors are reported to the user by ChatLLM, not crashes
    }
    return 0;
}
