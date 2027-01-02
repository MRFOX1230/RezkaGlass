#!/bin/zsh
set -euo pipefail

# Скачивает и проверяет встроенные AI-модели в локальный кэш сборки (build/models).
# Сами файлы моделей в репозитории не хранятся: они попадают только в готовый .app/.dmg.
SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
MODELS_DIR="${REZKAGLASS_MODELS_DIR:-$PROJECT_DIR/build/models}"

mkdir -p "$MODELS_DIR/EmbeddingGemma2" "$MODELS_DIR/TinyASR"

fetch_file() {
    local out="$1"
    local expected="$2"
    local gzipped="$3"
    local url1="$4"
    local url2="${5:-}"

    mkdir -p "${out:h}"
    if [[ -f "$out" && "$(shasum -a 256 "$out" | awk '{print $1}')" == "$expected" ]]; then
        echo "  ✓ ${out:t}"
        return 0
    fi

    local tmp="${out}.part"
    local gz_tmp="${out}.gz.part"
    rm -f "$tmp" "$gz_tmp"

    local url
    for url in "$url1" "$url2"; do
        [[ -z "$url" ]] && continue
        echo "▸ Загрузка ${out:t}…"
        rm -f "$tmp" "$gz_tmp"
        if [[ "$gzipped" == "1" ]]; then
            if curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$gz_tmp" "$url" \
                && gzip -dc "$gz_tmp" > "$tmp"; then
                rm -f "$gz_tmp"
            else
                rm -f "$tmp" "$gz_tmp"
                continue
            fi
        else
            if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp" "$url"; then
                rm -f "$tmp"
                continue
            fi
        fi

        local actual
        actual="$(shasum -a 256 "$tmp" | awk '{print $1}')"
        if [[ "$actual" == "$expected" ]]; then
            mv -f "$tmp" "$out"
            return 0
        fi
        echo "⚠️ Контрольная сумма ${out:t} не совпала, пробуем другой источник…" >&2
        rm -f "$tmp"
    done

    echo "❌ Не удалось загрузить ${out:t} (ожидался SHA-256 $expected)" >&2
    return 1
}

echo "▸ Проверка AI-моделей в $MODELS_DIR"
fetch_file \
    "$MODELS_DIR/EmbeddingGemma2/embeddinggemma-2-Q8_0.gguf" \
    "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135" \
    "0" \
    "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/main/embeddinggemma-2-Q8_0.gguf"

fetch_file \
    "$MODELS_DIR/TinyASR/en-ru-uk.tzf" \
    "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69" \
    "1" \
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/en-ru-uk.tzf.gz" \
    "https://github.com/NousResearch/hermes-asr/releases/download/models-0b8ad96c/en-ru-uk.tzf.gz"

fetch_file \
    "$MODELS_DIR/TinyASR/silero_vad.onnx" \
    "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31" \
    "1" \
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/silero_vad.onnx.gz" \
    "https://github.com/NousResearch/hermes-asr/releases/download/models-0b8ad96c/silero_vad.onnx.gz"

echo "✔ AI-модели готовы: $MODELS_DIR"
