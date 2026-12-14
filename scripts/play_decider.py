"""Offline Choice benchmark adapters. Run each bundle in its own Python environment."""
import json
import math
import sys
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from play_nanojev import choice_input


def clm_engine(folder):
    import torch
    from clm import Engine
    from transformers import AutoModel, AutoTokenizer, BitsAndBytesConfig

    tokenizer = AutoTokenizer.from_pretrained(folder / "base", padding_side="left")
    quant = BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_quant_type="nf4",
                               bnb_4bit_compute_dtype=torch.bfloat16)
    model = AutoModel.from_pretrained(folder / "base", quantization_config=quant,
                                      dtype=torch.bfloat16, device_map={"": 0}).eval()

    class LocalEncoder:
        @torch.inference_mode()
        def embed(self, texts):
            inputs = tokenizer(texts, padding=True, return_tensors="pt").to("cuda")
            hidden = model(**inputs, use_cache=False).last_hidden_state[:, -1].float()
            vectors = torch.nn.functional.normalize(hidden, dim=-1)
            return vectors.cpu().numpy(), int(inputs.attention_mask.sum())

    return Engine(embedder=LocalEncoder(), checkpoint=str(folder / "model" / "CLM_v0.1-8B.pt"),
                  device="cuda", action_cache="64MB")


def load(folder):
    folder = folder.resolve()
    model = folder / "model"
    if not model.is_dir():
        raise ValueError(f"missing local checkpoint: {model}")
    if folder.name.startswith("d3-"):
        # Import only the explicitly selected, locally staged release.
        sys.path.insert(0, str(model))
        from d3_runtime import D3, backbone_class

        if folder.name == "d3-flash":
            import torch
            from transformers import BitsAndBytesConfig

            # The release loader does not forward quantization_config to its backbone.
            cls = backbone_class(json.loads((model / "config.json").read_text())["model_type"])
            original = cls.from_pretrained
            quant = BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_quant_type="nf4",
                                       bnb_4bit_compute_dtype=torch.bfloat16)

            def quantized(*args, **kwargs):
                return original(*args, **kwargs, quantization_config=quant)

            with patch.object(cls, "from_pretrained", quantized):
                engine = D3.from_pretrained(str(model), device="cuda:0")
            if not engine.backbone.is_loaded_in_4bit:
                raise RuntimeError("expected NF4 backbone")
        else:
            engine = D3.from_pretrained(str(model), device="cuda:0")
        predict = engine.system_one
    elif folder.name in ("laya", "laya-multilingual"):
        import laya

        predict = laya.load(str(model), device="cuda").predict
    elif folder.name == "strands":
        from strands_decider.infer import load_engine
        from strands_decider.schema import SystemOneRequest

        engine = load_engine(str(model), device="cuda")

        def predict(**payload):
            return engine.evaluate(SystemOneRequest(**payload)).model_dump()
    elif folder.name == "clm":
        predict = clm_engine(folder).answer
    else:
        raise ValueError(f"unsupported model bundle: {folder.name}")

    def probabilities(payload):
        values = predict(**payload)["answers"]["action"]["probabilities"]
        if folder.name in ("strands", "laya", "laya-multilingual"):
            # These APIs round each probability to four decimal places.
            total = math.fsum(values.values())
            if (not values or abs(total - 1) > len(values) * .00005 + 1e-12
                    or not all(0 <= p <= 1 for p in values.values())):
                raise ValueError("invalid rounded distribution")
            return {k: p / total for k, p in values.items()}
        return values

    return probabilities


def scorer(folder):
    predict = load(folder)

    def score(rules, strategy, request):
        return predict(choice_input(rules, strategy, request))

    return score


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        predict = load(Path(sys.argv[1]).parent)
        predict(dict(state="Initialization", questions=dict(action=dict(
            type="choice", instructions="Select one.", criteria={"A": "first", "B": "second"}))))
        print("ready", file=sys.__stdout__, flush=True)
        for line in sys.stdin.buffer:
            item, = json.loads(line)["states"]
            result = predict(dict(state=item["state"], questions=item["questions"]))
            print(json.dumps(result, allow_nan=False), file=sys.__stdout__, flush=True)
