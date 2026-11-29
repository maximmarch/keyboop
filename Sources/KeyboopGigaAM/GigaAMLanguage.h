#pragma once

#include <array>
#include <bitset>
#include <cstdint>

namespace {
constexpr int languageSlots = 32;

// Matches upstream gigaam/language.py, LanguageEmbedding._vector.
// Slot 0 is auto; an explicit set uses the model configuration's slots 1...31.
inline std::array<float, languageSlots> languageVector(uint32_t mask) {
    if (!mask) mask = 1;
    const std::bitset<languageSlots> selected(mask);
    const float weight = 1.0f / static_cast<float>(selected.count());
    std::array<float, languageSlots> vector{};
    for (int slot = 0; slot < languageSlots; ++slot) {
        if (selected[slot]) vector[slot] = weight;
    }
    return vector;
}
}
