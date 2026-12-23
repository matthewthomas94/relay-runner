#!/usr/bin/env python3
"""Export the reference encoder and decoder to ONNX for the ONNX Runtime prototype (RR-653).

    uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt \
        --with onnx==1.17.0 rust/relay-lipread-proto/export_onnx.py

encoder.onnx takes any number of frames. encoder-<T>.onnx has every shape fixed, which is
what the Core ML execution provider wants; that needs one file per clip length.
"""
import argparse
import os
import sys
from pathlib import Path

import torch
import torch.nn.functional as F

CACHE = Path.home() / "Library/Caches/relay-runner/lipread-reference"
sys.path.insert(0, str(CACHE / "speechless/Engine"))
import flare  # noqa: E402


class Cross(torch.nn.Module):
    """Encoder output -> the cross-attention keys and values of every layer."""

    def __init__(self, decoder):
        super().__init__()
        self.d = decoder

    def forward(self, enc):
        def heads(x):
            return x.view(1, -1, 4, 192).transpose(1, 2)
        return (torch.stack([heads(layer.encoder_attn.k_proj(enc)) for layer in self.d.layers]),
                torch.stack([heads(layer.encoder_attn.v_proj(enc)) for layer in self.d.layers]))


class Step(torch.nn.Module):
    """One token per beam. `parents` picks the beam each cached history comes from."""

    def __init__(self, decoder):
        super().__init__()
        self.d = decoder

    def forward(self, tokens, position, parents, self_k, self_v, cross_k, cross_v):
        x = self.d.embed_tokens(tokens)[:, None] + self.d.positions[position]
        self_k, self_v = self_k[:, parents], self_v[:, parents]
        keys, values = [], []

        def heads(x):
            return x.view(-1, 1, 4, 192).transpose(1, 2)

        def attend(attn, q, k, v):
            weights = torch.softmax(q @ k.transpose(2, 3) / 192 ** 0.5, dim=-1)
            return attn.out_proj((weights @ v).transpose(1, 2).reshape(-1, 1, 768))

        for i, layer in enumerate(self.d.layers):
            norm = layer.self_attn_layer_norm(x)
            a = layer.self_attn
            k = torch.cat([self_k[i], heads(a.k_proj(norm))], dim=2)
            v = torch.cat([self_v[i], heads(a.v_proj(norm))], dim=2)
            keys.append(k)
            values.append(v)
            x = x + attend(a, heads(a.q_proj(norm)), k, v)
            c = layer.encoder_attn
            x = x + attend(c, heads(c.q_proj(layer.encoder_attn_layer_norm(x))), cross_k[i], cross_v[i])
            x = x + layer.fc2(F.relu(layer.fc1(layer.final_layer_norm(x))))
        logits = F.linear(self.d.layer_norm(x)[:, 0], self.d.embed_tokens.weight)
        return logits, torch.stack(keys), torch.stack(values)


def export(model, inputs, path, names, outputs, axes=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    torch.onnx.export(model, inputs, str(path), input_names=names, output_names=outputs,
                      dynamic_axes=axes, opset_version=17, do_constant_folding=True)
    print(path, f"{path.stat().st_size:,}", flush=True)


def export_decoder(decoder, out):
    export(Cross(decoder), (torch.zeros(1, 100, 768),), out / "cross.onnx", ["encoder"],
           ["cross_k", "cross_v"], {"encoder": {1: "frames"}, "cross_k": {3: "frames"}, "cross_v": {3: "frames"}})
    past = torch.zeros(6, 2, 4, 3, 192)
    cross = torch.zeros(6, 1, 4, 100, 192)
    cache = {1: "beams", 3: "past"}
    grown = {1: "next_beams", 3: "length"}
    export(Step(decoder),
           (torch.tensor([5, 6]), torch.tensor(5), torch.tensor([0, 1]), past, past, cross, cross),
           out / "step.onnx", ["tokens", "position", "parents", "self_k", "self_v", "cross_k", "cross_v"],
           ["logits", "next_k", "next_v"],
           {"tokens": {0: "next_beams"}, "parents": {0: "next_beams"}, "self_k": cache, "self_v": cache,
            "cross_k": {3: "frames"}, "cross_v": {3: "frames"}, "logits": {0: "next_beams"},
            "next_k": grown, "next_v": grown})


@torch.no_grad()
def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model-dir", type=Path, default=Path(
        os.getenv("RELAY_LIPREAD_MODEL_DIR") or
        Path.home() / "Library/Application Support/relay-runner/models/lipread"))
    parser.add_argument("--out", type=Path, default=CACHE / "onnx")
    parser.add_argument("parts", nargs="*", default=["decoder", "any", "50", "100", "200", "400"],
                        help="decoder, any (any number of frames) or a fixed number of frames")
    args = parser.parse_args()
    reader = flare.load(args.model_dir, device="cpu")
    names, outputs = ["lip", "face"], ["encoder"]
    for part in args.parts:
        if part == "decoder":
            export_decoder(reader.decoder, args.out)
        elif part == "any":
            clip = torch.zeros(1, 1, 100, 88, 88)
            export(reader.encoder, (clip, clip), args.out / "encoder.onnx", names, outputs,
                   {"lip": {2: "frames"}, "face": {2: "frames"}, "encoder": {1: "frames"}})
        else:
            clip = torch.zeros(1, 1, int(part), 88, 88)
            export(reader.encoder, (clip, clip), args.out / f"encoder-{part}.onnx", names, outputs)


if __name__ == "__main__":
    main()
