#include "../../Sources/KeyboopGigaAM/GigaAMLanguage.h"
#include <cassert>

int main() {
    // LanguageEmbedding._vector normalizes the equally weighted explicit languages.
    std::array<float, 32> expected{};
    expected[1] = expected[2] = 0.5f;  // ru, en in the pinned multilingual-v2 configuration
    assert(languageVector(6) == expected);
    for (int slot = 0; slot < 32; ++slot) {
        expected.fill(0.f);
        expected[slot] = 1.f;
        assert(languageVector(uint32_t{1} << slot) == expected);
    }
    assert(languageVector(0) == languageVector(1));
}
