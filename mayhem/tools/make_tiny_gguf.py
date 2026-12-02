#!/usr/bin/env python3
"""Write a tiny but complete GGUF v3 llama model (SPM vocab + f32 weights) for the fuzz_gguf_load
seed corpus. Pure Python (no numpy / gguf-py), deterministic output.

usage: make_tiny_gguf.py OUT.gguf [n_layer] [with_output_tensor:0|1]
"""
import struct
import sys

ALIGN = 32
T_U32, T_I32, T_F32, T_BOOL, T_STR, T_ARR = 4, 5, 6, 7, 8, 9


def s(x):
    b = x.encode()
    return struct.pack('<Q', len(b)) + b


def kv(key, typ, val):
    out = s(key) + struct.pack('<I', typ)
    if typ == T_U32:
        out += struct.pack('<I', val)
    elif typ == T_I32:
        out += struct.pack('<i', val)
    elif typ == T_F32:
        out += struct.pack('<f', val)
    elif typ == T_BOOL:
        out += struct.pack('<B', 1 if val else 0)
    elif typ == T_STR:
        out += s(val)
    elif typ == T_ARR:
        et, items = val
        out += struct.pack('<IQ', et, len(items))
        for it in items:
            out += s(it) if et == T_STR else struct.pack({T_F32: '<f', T_I32: '<i', T_U32: '<I'}[et], it)
    return out


def main():
    out = sys.argv[1]
    n_layer = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    with_output = (sys.argv[3] != '0') if len(sys.argv) > 3 else True
    n_embd, n_head, n_head_kv, n_ff, n_ctx = 8, 2, 1, 16, 128
    head = n_embd // n_head

    # SPM vocab: unk/bos/eos, the 256 byte-fallback tokens, then a few pieces and a control token.
    tokens, scores, types = ['<unk>', '<s>', '</s>'], [0.0, 0.0, 0.0], [2, 3, 3]
    for b in range(256):
        tokens.append('<0x%02X>' % b); scores.append(0.0); types.append(6)
    for i, p in enumerate(['▁', '▁Hello', '▁world', '!', 'user', '1', '+', '=', '?', '▁H', 'el', 'lo']):
        tokens.append(p); scores.append(-1.0 - i); types.append(1)
    tokens += ['<|im_start|>', '<|im_end|>']; scores += [0.0, 0.0]; types += [3, 3]
    n_vocab = len(tokens)

    kvs = [
        kv('general.architecture', T_STR, 'llama'),
        kv('general.name', T_STR, 'tiny-llama-fuzz-seed'),
        kv('general.alignment', T_U32, ALIGN),
        kv('llama.context_length', T_U32, n_ctx),
        kv('llama.embedding_length', T_U32, n_embd),
        kv('llama.block_count', T_U32, n_layer),
        kv('llama.feed_forward_length', T_U32, n_ff),
        kv('llama.attention.head_count', T_U32, n_head),
        kv('llama.attention.head_count_kv', T_U32, n_head_kv),
        kv('llama.rope.dimension_count', T_U32, head),
        kv('llama.attention.layer_norm_rms_epsilon', T_F32, 1e-5),
        kv('tokenizer.ggml.model', T_STR, 'llama'),
        kv('tokenizer.ggml.tokens', T_ARR, (T_STR, tokens)),
        kv('tokenizer.ggml.scores', T_ARR, (T_F32, scores)),
        kv('tokenizer.ggml.token_type', T_ARR, (T_I32, types)),
        kv('tokenizer.ggml.bos_token_id', T_U32, 1),
        kv('tokenizer.ggml.eos_token_id', T_U32, 2),
        kv('tokenizer.ggml.add_bos_token', T_BOOL, True),
        kv('tokenizer.chat_template', T_STR,
           "{% for m in messages %}<|im_start|>{{ m['role'] }}\n{{ m['content'] }}<|im_end|>\n{% endfor %}"),
    ]

    tensors = [('token_embd.weight', [n_embd, n_vocab]), ('output_norm.weight', [n_embd])]
    if with_output:
        tensors.append(('output.weight', [n_embd, n_vocab]))
    kvd = head * n_head_kv
    for i in range(n_layer):
        p = 'blk.%d.' % i
        tensors += [(p + 'attn_norm.weight', [n_embd]), (p + 'attn_q.weight', [n_embd, n_embd]),
                    (p + 'attn_k.weight', [n_embd, kvd]), (p + 'attn_v.weight', [n_embd, kvd]),
                    (p + 'attn_output.weight', [n_embd, n_embd]), (p + 'ffn_norm.weight', [n_embd]),
                    (p + 'ffn_gate.weight', [n_embd, n_ff]), (p + 'ffn_down.weight', [n_ff, n_embd]),
                    (p + 'ffn_up.weight', [n_embd, n_ff])]

    info, data, off = b'', b'', 0
    for k, (name, dims) in enumerate(tensors):
        n = 1
        for d in dims:
            n *= d
        info += s(name) + struct.pack('<I', len(dims)) + b''.join(struct.pack('<Q', d) for d in dims)
        info += struct.pack('<IQ', 0, off)  # GGML_TYPE_F32
        norm = name.endswith('norm.weight')
        blob = b''.join(struct.pack('<f', 1.0 if norm else ((j * 7 + k) % 13 - 6) / 64.0) for j in range(n))
        blob += b'\0' * (-len(blob) % ALIGN)
        data += blob
        off += len(blob)

    hdr = b'GGUF' + struct.pack('<IQQ', 3, len(tensors), len(kvs)) + b''.join(kvs) + info
    hdr += b'\0' * (-len(hdr) % ALIGN)
    with open(out, 'wb') as f:
        f.write(hdr + data)


if __name__ == '__main__':
    main()
