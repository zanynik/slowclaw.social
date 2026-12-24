# Prototype tools

The app links journal entries to ideas with a small sentence model, all-MiniLM-L6-v2. `minilm.py` is
the same model in plain numpy and mirrors `ios-app/SlowClawApp/Atlas/MiniLM.swift`; `parity.py` checks it
against the official ONNX export, and `export.py` writes the app's weights and the golden vectors its unit
test uses.

Journal data never goes into this repository.

```bash
python3 -m venv /tmp/proto && /tmp/proto/bin/pip install numpy onnxruntime tokenizers
# model files: config.json, vocab.txt, tokenizer.json, model.safetensors, model.onnx from
# huggingface.co/sentence-transformers/all-MiniLM-L6-v2 into ./minilm
```
