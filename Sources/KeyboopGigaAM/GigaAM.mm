#include <Accelerate/Accelerate.h>
#import <CoreML/CoreML.h>
#include <onnxruntime_cxx_api.h>
#include "GigaAMLanguage.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>
#include "GigaAMStreamCoreML.hpp"

namespace {

constexpr int sampleRate = 16000;
constexpr int windowSize = 320;
constexpr int hopSize = 160;
constexpr int melBins = 64;
constexpr int frequencyBins = windowSize / 2 + 1;

using CoreMLPredictor = void *(*)(void *context, void *model, void *inputs);

void checkCancellation(const std::atomic<bool> &cancelled) {
    if (cancelled.load(std::memory_order_relaxed)) throw std::runtime_error("Recognition cancelled");
}

class MelFrontend {
    using DFT = std::unique_ptr<vDSP_DFT_SetupStruct, decltype(&vDSP_DFT_DestroySetup)>;
    DFT dft{vDSP_DFT_zop_CreateSetup(nullptr, windowSize, vDSP_DFT_FORWARD), vDSP_DFT_DestroySetup};
    std::array<float, windowSize> window{};
    std::array<std::array<float, frequencyBins>, melBins> filters{};

public:
    MelFrontend() {
        if (!dft) throw std::runtime_error("Could not create GigaAM DFT");
        for (int i = 0; i < windowSize; ++i) {
            window[i] = 0.5f - 0.5f * std::cos(2.0 * M_PI * i / windowSize);
        }
        // The model uses a periodic Hann window and unnormalized HTK mel triangles.
        std::array<double, melBins + 2> edges{};
        const double high = 2595 * std::log10(1 + sampleRate / 1400.0);
        for (int i = 0; i <= melBins + 1; ++i) {
            edges[i] = 700 * (std::pow(10.0, high * i / (melBins + 1) / 2595) - 1);
        }
        for (int band = 0; band < melBins; ++band) {
            for (int bin = 0; bin < frequencyBins; ++bin) {
                const double hz = bin * sampleRate / double(windowSize);
                const double rising = (hz - edges[band]) / (edges[band + 1] - edges[band]);
                const double falling = (edges[band + 2] - hz) / (edges[band + 2] - edges[band + 1]);
                filters[band][bin] = std::max(0.0, std::min(rising, falling));
            }
        }
    }

    std::vector<float> compute(const float *pcm, int count, int64_t frames, const std::atomic<bool> &cancelled) const {
        std::array<float, windowSize> input{}, zero{}, real{}, imaginary{};
        std::array<float, frequencyBins> power{};
        std::vector<float> features(melBins * frames);
        for (int64_t frame = 0; frame < frames; ++frame) {
            if (frame % 16 == 0) checkCancellation(cancelled);
            for (int i = 0; i < windowSize; ++i) {
                const int64_t index = frame * hopSize + i;
                input[i] = index < count && std::isfinite(pcm[index]) ? pcm[index] * window[i] : 0;
            }
            vDSP_DFT_Execute(dft.get(), input.data(), zero.data(), real.data(), imaginary.data());
            for (int bin = 0; bin < frequencyBins; ++bin) {
                power[bin] = real[bin] * real[bin] + imaginary[bin] * imaginary[bin];
            }
            for (int band = 0; band < melBins; ++band) {
                float sum;
                vDSP_dotpr(filters[band].data(), 1, power.data(), 1, &sum, frequencyBins);
                features[band * frames + frame] = std::log(std::clamp(sum, 1e-9f, 1e9f));
            }
        }
        return features;
    }
};

// SentencePiece serializes each vocabulary entry as field 1 of ModelProto.
// Inference needs the piece text and type only.
uint64_t protobufVarint(std::string_view &data) {
    uint64_t result = 0;
    for (int shift = 0; shift <= 63 && !data.empty(); shift += 7) {
        const uint8_t byte = static_cast<uint8_t>(data.front());
        data.remove_prefix(1);
        if (shift == 63 && byte > 1) break;
        result |= uint64_t(byte & 127) << shift;
        if (byte < 128) return result;
    }
    throw std::runtime_error("Invalid SentencePiece varint");
}

std::string_view protobufBytes(std::string_view &data, uint64_t count) {
    if (count > data.size()) throw std::runtime_error("Truncated SentencePiece model");
    const auto result = data.substr(0, count);
    data.remove_prefix(count);
    return result;
}

void skipProtobufField(std::string_view &data, uint64_t tag) {
    switch (tag & 7) {
        case 0: protobufVarint(data); return;
        case 1: protobufBytes(data, 8); return;
        case 2: protobufBytes(data, protobufVarint(data)); return;
        case 5: protobufBytes(data, 4); return;
        default: throw std::runtime_error("Invalid SentencePiece field");
    }
}

std::vector<std::string> readVocabulary(const char *path) {
    std::ifstream file(path, std::ios::binary);
    if (!file) throw std::runtime_error("Cannot open SentencePiece model");
    const std::string bytes{std::istreambuf_iterator<char>(file), {}};
    std::string_view data(bytes);
    std::vector<std::string> pieces;
    while (!data.empty()) {
        const auto tag = protobufVarint(data);
        if (tag != 10) {
            skipProtobufField(data, tag);
            continue;
        }
        auto entry = protobufBytes(data, protobufVarint(data));
        std::string piece;
        uint64_t type = 1;
        while (!entry.empty()) {
            const auto field = protobufVarint(entry);
            if (field == 10) {
                piece = protobufBytes(entry, protobufVarint(entry));
            } else if (field == 24) {
                type = protobufVarint(entry);
            } else {
                skipProtobufField(entry, field);
            }
        }
        switch (type) {
            case 1: case 4: pieces.push_back(std::move(piece)); break;
            case 2: pieces.emplace_back(" ⁇ "); break;
            case 6:
                if (piece.size() != 6 || piece.compare(0, 3, "<0x") != 0 || piece.back() != '>') {
                    throw std::runtime_error("Invalid SentencePiece byte token");
                }
                pieces.emplace_back(1, static_cast<char>(std::stoi(piece.substr(3, 2), nullptr, 16)));
                break;
            default: pieces.emplace_back(); break;
        }
    }
    if (pieces.empty()) throw std::runtime_error("Empty SentencePiece vocabulary");
    return pieces;
}

const Ort::Env &environment() {
    static const Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "KeyboopGigaAM");
    return env;
}

Ort::SessionOptions sessionOptions(int threads) {
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(threads);
    options.SetGraphOptimizationLevel(ORT_ENABLE_EXTENDED);
    options.AddConfigEntry("session.intra_op.allow_spinning", "0");
    return options;
}

std::runtime_error coreMLError(NSError *error) {
    return std::runtime_error(error.localizedDescription.UTF8String ?: "Core ML encoder failed");
}

// The two pinned MLPrograms have fixed-size input buffers and a separate valid length.
// Keep both projection heads for the original RNN-T advance graph, trimming its padded tail.
std::vector<Ort::Value> encodeCoreML(MLModel *model, const float *features, int64_t frames,
                                      const std::array<float, languageSlots> &language,
                                      CoreMLPredictor predictor, void *context) {
    @autoreleasepool {
        constexpr int capacity = 1600;
        if (frames < 1 || frames > capacity) throw std::runtime_error("GigaAM Core ML frame limit exceeded");
        NSError *error = nil;
        auto array = [&](NSArray<NSNumber *> *shape, MLMultiArrayDataType type) {
            auto value = [[MLMultiArray alloc] initWithShape:shape dataType:type error:&error];
            if (!value) throw coreMLError(error);
            return value;
        };
        auto audio = array(@[@1, @(melBins), @(capacity)], MLMultiArrayDataTypeFloat32);
        [audio getMutableBytesWithHandler:^(void *bytes, NSInteger, NSArray<NSNumber *> *strides) {
            auto *data = static_cast<float *>(bytes);
            const auto bandStride = strides[1].integerValue, timeStride = strides[2].integerValue;
            for (int band = 0; band < melBins; ++band) {
                auto *row = data + band * bandStride;
                for (int t = 0; t < capacity; ++t)
                    row[t * timeStride] = t < frames ? features[band * frames + t] : 0.f;
            }
        }];
        auto length = array(@[@1], MLMultiArrayDataTypeInt32);
        length[0] = @(frames);
        NSMutableDictionary *inputs = [@{@"features": audio, @"feature_lengths": length} mutableCopy];
        if (model.modelDescription.inputDescriptionsByName[@"language_vector"]) {
            auto vector = array(@[@1, @(languageSlots)], MLMultiArrayDataTypeFloat32);
            for (int i = 0; i < languageSlots; ++i) vector[i] = @(language[i]);
            inputs[@"language_vector"] = vector;
        }
        auto provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:inputs error:&error];
        if (!provider) throw coreMLError(error);
        // The app supplies a Swift async prediction with operation-scoped cancellation.
        id<MLFeatureProvider> result = predictor
            ? (__bridge_transfer id<MLFeatureProvider>)predictor(context, (__bridge void *)model, (__bridge void *)provider)
            : [model predictionFromFeatures:provider error:&error];
        if (!result) throw coreMLError(error);
        auto heads = [result featureValueForName:@"head_outputs"].multiArrayValue;
        auto lengths = [result featureValueForName:@"encoded_lengths"].multiArrayValue;
        constexpr int width = 320;
        if (lengths.count != 1 || lengths.dataType != MLMultiArrayDataTypeInt32 ||
            heads.dataType != MLMultiArrayDataTypeFloat32 || heads.shape.count != 4 ||
            heads.shape[0].intValue != 2 || heads.shape[1].intValue != 1 || heads.shape[3].intValue != width)
            throw std::runtime_error("Unexpected GigaAM Core ML output");
        const int64_t rows = lengths[0].longLongValue;
        if (rows <= 0 || rows > heads.shape[2].integerValue) throw std::runtime_error("Invalid encoded length");
        Ort::AllocatorWithDefaultOptions allocator;
        const int64_t shape[] = {2, 1, rows, width};
        const int64_t scalar[] = {1};
        std::vector<Ort::Value> output;
        output.push_back(Ort::Value::CreateTensor<float>(allocator, shape, 4));
        output.push_back(Ort::Value::CreateTensor<int64_t>(allocator, scalar, 1));
        *output[1].GetTensorMutableData<int64_t>() = rows;
        float *out = output[0].GetTensorMutableData<float>();
        [heads getBytesWithHandler:^(const void *bytes, NSInteger) {
            auto strides = heads.strides;
            const auto headStride = strides[0].integerValue, rowStride = strides[2].integerValue;
            const auto columnStride = strides[3].integerValue;
            for (int h = 0; h < 2; ++h) {
                for (int64_t t = 0; t < rows; ++t) {
                    const auto *row = static_cast<const float *>(bytes) + h * headStride + t * rowStride;
                    auto *dest = out + (h * rows + t) * width;
                    if (columnStride == 1) std::copy_n(row, width, dest);
                    else for (int c = 0; c < width; ++c) dest[c] = row[c * columnStride];
                }
            }
        }];
        return output;
    }
}

struct Recognizer {
    MelFrontend frontend;
    std::vector<std::string> pieces;
    MLModel *coreML;
    std::atomic<bool> cancelled{false};
    CoreMLPredictor predictor = nullptr;
    void *predictionContext = nullptr;
    Ort::Session encoder{nullptr};
    Ort::Session advance;
    Ort::RunOptions runOptions;
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::string text;

    Recognizer(const char *encoderPath, const char *advancePath, const char *tokenizerPath, int threads,
               MLModel *coreML = nil)
        : pieces(readVocabulary(tokenizerPath)), coreML(coreML),
          advance(environment(), advancePath, sessionOptions(threads)) {
        if (!coreML) encoder = Ort::Session(environment(), encoderPath, sessionOptions(threads));
    }

    std::vector<Ort::Value> encodeONNX(std::vector<float> &features, int64_t frames,
                                       std::array<float, languageSlots> &language) {
        const int64_t featureShape[] = {1, melBins, frames};
        const int64_t lengthShape[] = {1};
        const int64_t languageShape[] = {1, languageSlots};

        const char *encoderInputs[] = {"audio_signal", "length", "language_vector"};
        const char *encoderOutputs[] = {"head_outputs", "encoded_len"};
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor<float>(memory, features.data(), features.size(), featureShape, 3),
            Ort::Value::CreateTensor<int64_t>(memory, &frames, 1, lengthShape, 1),
            Ort::Value::CreateTensor<float>(memory, language.data(), language.size(), languageShape, 2)
        };
        return encoder.Run(runOptions, encoderInputs, inputs, encoder.GetInputCount(), encoderOutputs, 2);
    }

    void run(const float *pcm, int count, uint32_t languageMask) {
        const int paddedCount = std::max(count, sampleRate);
        const int64_t frames = 1 + (paddedCount - windowSize) / hopSize;
        auto features = frontend.compute(pcm, count, frames, cancelled);
        checkCancellation(cancelled);
        auto language = languageVector(languageMask);
        auto encoded = coreML ? encodeCoreML(coreML, features.data(), frames, language, predictor, predictionContext)
                              : encodeONNX(features, frames, language);
        checkCancellation(cancelled);
        const char *advanceInputs[] = {"projected", "lengths"};
        const char *advanceOutputs[] = {"tokens"};
        auto decoded = advance.Run(runOptions, advanceInputs, encoded.data(), encoded.size(), advanceOutputs, 1);
        const auto shape = decoded[0].GetTensorTypeAndShapeInfo().GetShape();
        if (shape.size() != 3 || shape[1] < 1 || shape[2] != 1) {
            throw std::runtime_error("Unexpected GigaAM token tensor shape");
        }

        // The first head emits the formatted transcript. The graph pads with -1.
        const auto *tokens = decoded[0].GetTensorData<int64_t>();
        text.clear();
        for (int64_t row = 0; row < shape[0]; ++row) {
            const int64_t token = tokens[row * shape[1]];
            if (token >= 0 && static_cast<size_t>(token) < pieces.size()) text += pieces[token];
        }
    }
};

#include "GigaAMStream.hpp"

}  // namespace

extern "C" void *keyboop_gigaam_stream_open(const char *frontend, const char *encoder, const char *decoder,
                                             const char *joint, const char *tokenizer, int threads, bool cpuOnly) {
    try {
        if (!frontend || !encoder || !decoder || !joint || !tokenizer || threads < 1) return nullptr;
        return new GigaAMStream(frontend, encoder, decoder, joint, tokenizer, threads, cpuOnly);
    } catch (const std::exception &error) {
        std::fprintf(stderr, "Keyboop GigaAM stream open: %s\n", error.what());
        return nullptr;
    }
}

// The installer verifies the exported MLProgram with the same runtime as dictation.
// compileModelAtURL is available on the user's Mac without Xcode command line tools.
extern "C" bool keyboop_gigaam_stream_compile_encoder(const char *packagePath, const char *destinationPath) {
    if (!packagePath || !destinationPath) return false;
    @autoreleasepool {
        NSURL *source = [NSURL fileURLWithFileSystemRepresentation:packagePath isDirectory:YES relativeToURL:nil];
        NSURL *destination = [NSURL fileURLWithFileSystemRepresentation:destinationPath isDirectory:YES relativeToURL:nil];
        NSError *error = nil;
        NSURL *compiled = [MLModel compileModelAtURL:source error:&error];
        if (compiled && [[NSFileManager defaultManager] moveItemAtURL:compiled toURL:destination error:&error]) return true;
        if (compiled) [[NSFileManager defaultManager] removeItemAtURL:compiled error:nullptr];
        std::fprintf(stderr, "Keyboop GigaAM encoder compile: %s\n",
                     error.localizedDescription.UTF8String ?: "Cannot compile streaming encoder");
        return false;
    }
}

extern "C" void keyboop_gigaam_stream_close(void *stream) { delete static_cast<GigaAMStream *>(stream); }
extern "C" void keyboop_gigaam_stream_reset(void *stream) {
    if (stream) static_cast<GigaAMStream *>(stream)->reset();
}
extern "C" bool keyboop_gigaam_stream_begin_with_language_mask(void *stream, uint32_t languageMask) {
    return stream && static_cast<GigaAMStream *>(stream)->begin(languageMask);
}
extern "C" bool keyboop_gigaam_stream_begin(void *stream) {
    return keyboop_gigaam_stream_begin_with_language_mask(stream, 1);
}
extern "C" void keyboop_gigaam_stream_abort(void *stream, bool value) {
    if (stream) static_cast<GigaAMStream *>(stream)->abort(value);
}
extern "C" void keyboop_gigaam_stream_set_predictor(void *stream, void *context, CoreMLPredictor callback) {
    if (stream) static_cast<GigaAMStream *>(stream)->setPredictor(context, callback);
}
extern "C" const char *keyboop_gigaam_stream_feed(void *stream, const float *pcm, int count) {
    return stream ? static_cast<GigaAMStream *>(stream)->process(pcm, count, false) : nullptr;
}
extern "C" const char *keyboop_gigaam_stream_finish(void *stream) {
    return stream ? static_cast<GigaAMStream *>(stream)->process(nullptr, 0, true) : nullptr;
}

extern "C" void *keyboop_gigaam_open(const char *encoder, const char *advance, const char *tokenizer, int threads) {
    try {
        return new Recognizer(encoder, advance, tokenizer, threads);
    } catch (const std::exception &error) {
        std::fprintf(stderr, "Keyboop GigaAM: %s\n", error.what());
        return nullptr;
    }
}

extern "C" void keyboop_gigaam_close(void *recognizer) {
    delete static_cast<Recognizer *>(recognizer);
}

extern "C" void *keyboop_gigaam_open_coreml(const char *compiledPath, const char *advance,
                                            const char *tokenizer, int threads, bool cpuOnly) {
    @autoreleasepool {
        try {
            auto config = [[MLModelConfiguration alloc] init];
            config.computeUnits = cpuOnly ? MLComputeUnitsCPUOnly : MLComputeUnitsCPUAndGPU;
            NSError *error = nil;
            auto url = [NSURL fileURLWithPath:@(compiledPath) isDirectory:YES];
            auto model = [MLModel modelWithContentsOfURL:url configuration:config error:&error];
            if (!model) throw coreMLError(error);
            return new Recognizer(nullptr, advance, tokenizer, threads, model);
        } catch (const std::exception &error) {
            std::fprintf(stderr, "Keyboop GigaAM Core ML: %s\n", error.what());
            return nullptr;
        }
    }
}

extern "C" void keyboop_gigaam_set_predictor(void *recognizer, void *context, CoreMLPredictor predictor) {
    auto &model = *static_cast<Recognizer *>(recognizer);
    model.predictionContext = context;
    model.predictor = predictor;
}

extern "C" const char *keyboop_gigaam_run_with_language_mask(void *recognizer, const float *pcm, int count, uint32_t languageMask) {
    auto &model = *static_cast<Recognizer *>(recognizer);
    try {
        model.run(pcm, count, languageMask);
        return model.text.c_str();
    } catch (const std::exception &error) {
        std::fprintf(stderr, "Keyboop GigaAM: %s\n", error.what());
        return nullptr;
    }
}

extern "C" const char *keyboop_gigaam_run(void *recognizer, const float *pcm, int count, int languageSlot) {
    return keyboop_gigaam_run_with_language_mask(recognizer, pcm, count,
                                                 uint32_t{1} << std::clamp(languageSlot, 0, languageSlots - 1));
}

extern "C" void keyboop_gigaam_abort(void *recognizer, bool abort) {
    auto &model = *static_cast<Recognizer *>(recognizer);
    model.cancelled.store(abort, std::memory_order_relaxed);
    auto &run = model.runOptions;
    try {
        // ONNX Runtime permits changing this flag from the thread that cancels Run().
        if (abort) run.SetTerminate();
        else run.UnsetTerminate();
    } catch (const Ort::Exception &error) {
        std::fprintf(stderr, "Keyboop GigaAM: %s\n", error.what());
    }
}
