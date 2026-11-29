// Execute the 640 ms GigaAM v4 / Multilingual v2 RNN-T exports. The state order
// follows gigaam.onnx_utils._Encoder.forward_many. Per-utterance context and
// language are graph inputs, independent of the recurrent cache tensors.
// Included inside the GigaAM implementation to share its mel filter bank and tokenizer.
class StreamGraph {
    Ort::Session session;
    std::vector<std::string> inputNames, outputNames;
    std::vector<const char *> inputs, outputs;
    size_t languageIndex;
    bool dynamicContext = false;

    std::vector<Ort::Value> zeroState(size_t start) const {
        Ort::AllocatorWithDefaultOptions allocator;
        std::vector<Ort::Value> state;
        for (size_t i = start; i < inputs.size(); ++i) {
            if (i == languageIndex) continue;
            auto type = session.GetInputTypeInfo(i);
            auto info = type.GetTensorTypeAndShapeInfo();
            auto shape = info.GetShape();
            for (auto &dim : shape) if (dim < 0) dim = 1;  // single-stream symbolic batch
            auto kind = info.GetElementType();
            auto value = Ort::Value::CreateTensor(allocator, shape.data(), shape.size(), kind);
            size_t n = value.GetTensorTypeAndShapeInfo().GetElementCount();
            if (kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
                std::fill_n(value.GetTensorMutableData<float>(), n, 0.f);
            } else if (kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64) {
                std::fill_n(value.GetTensorMutableData<int64_t>(), n, int64_t{0});
            } else {
                throw std::runtime_error("Unsupported GigaAM streaming cache type");
            }
            state.emplace_back(std::move(value));
        }
        return state;
    }

public:
    StreamGraph(const char *path, int threads, size_t expectedInputs = 0, size_t expectedOutputs = 0)
        : session(environment(), path, sessionOptions(threads)), languageIndex(session.GetInputCount()) {
        if ((expectedInputs && session.GetInputCount() != expectedInputs) ||
            (expectedOutputs && session.GetOutputCount() != expectedOutputs))
            throw std::runtime_error("Unexpected GigaAM streaming graph input/output count");
        Ort::AllocatorWithDefaultOptions allocator;
        for (size_t i = 0; i < session.GetInputCount(); ++i) {
            inputNames.emplace_back(session.GetInputNameAllocated(i, allocator).get());
            if (inputNames.back() == "language_vector") languageIndex = i;
            if (inputNames.back() == "context_frames") {
                if (i != 2) throw std::runtime_error("Unexpected GigaAM context input order");
                dynamicContext = true;
            }
        }
        for (size_t i = 0; i < session.GetOutputCount(); ++i)
            outputNames.emplace_back(session.GetOutputNameAllocated(i, allocator).get());
        for (const auto &name : inputNames) inputs.push_back(name.c_str());
        for (const auto &name : outputNames) outputs.push_back(name.c_str());
    }

    bool usesDynamicContext() const { return dynamicContext; }

    void validateEncoder(bool multilingual) const {
        const bool conditioned = languageIndex < inputs.size();
        // Remaining inputs and outputs are position, cache_valid and the per-layer caches.
        const size_t extraInputs = size_t(dynamicContext) + size_t(conditioned);
        if (conditioned != multilingual || (conditioned && languageIndex != 4 + size_t(dynamicContext)) ||
            outputs.size() <= 4 || inputs.size() != outputs.size() + extraInputs ||
            (!multilingual && outputs.size() != 58))
            throw std::runtime_error("Unexpected GigaAM encoder cache or language interface");
    }

    std::vector<Ort::Value> run(const Ort::RunOptions &options, const std::vector<Ort::Value> &args) {
        return session.Run(options, inputs.data(), args.data(), args.size(), outputs.data(), outputs.size());
    }

    // State tensors remain owned by ORT. Move the output caches into the next call without copying their contents.
    std::vector<Ort::Value> advance(const Ort::RunOptions &options, std::vector<Ort::Value> args,
                                    std::vector<Ort::Value> &state, size_t resultCount,
                                    Ort::Value language = Ort::Value{nullptr}) {
        if (state.empty()) state = zeroState(args.size());
        for (auto &value : state) args.emplace_back(std::move(value));
        if (language) args.insert(args.begin() + languageIndex, std::move(language));
        auto result = run(options, args);
        state.clear();
        for (size_t i = resultCount; i < result.size(); ++i) state.emplace_back(std::move(result[i]));
        result.erase(result.begin() + resultCount, result.end());
        return result;
    }
};

class GigaAMStream {
    static constexpr int melChunk = 64, predictorWidth = 320;
    static constexpr int v4Blank = 1024, multilingualBlank = 4026;
    static constexpr int packetSamples = (melChunk - 1) * hopSize + windowSize;
    MelFrontend mel;
    StreamGraph frontend, decoder, joiner;
    std::unique_ptr<StreamGraph> encoder;
    std::unique_ptr<GigaAMStreamCoreML> coreML;
    std::vector<std::string> pieces;
    const int blank, width, maxSymbolsPerFrame;
    std::vector<float> frame;
    std::array<float, languageSlots> language{};
    Ort::RunOptions options;
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::atomic<bool> cancelled{false};
    std::vector<Ort::Value> frontendState, encoderState, decoderState;
    Ort::Value prediction{nullptr};
    std::vector<float> pending;
    std::string text;
    bool active = false;
    bool finished = false;

    template<class T> Ort::Value tensor(T *data, size_t count, std::initializer_list<int64_t> dims) {
        return Ort::Value::CreateTensor<T>(memory, data, count, dims.begin(), dims.size());
    }

    static int64_t outputLength(const Ort::Value &out) {
        auto info = out.GetTensorTypeAndShapeInfo();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64 || info.GetShape() != std::vector<int64_t>{1})
            throw std::runtime_error("Unexpected GigaAM streaming output length");
        return out.GetTensorData<int64_t>()[0];
    }

    void predict(int64_t token) {
        std::vector<Ort::Value> input;
        input.emplace_back(tensor(&token, 1, {1, 1}));
        auto output = decoder.advance(options, std::move(input), decoderState, 1);
        auto info = output[0].GetTensorTypeAndShapeInfo();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || info.GetElementCount() != predictorWidth)
            throw std::runtime_error("Unexpected GigaAM RNN-T predictor output");
        prediction = std::move(output.front());
    }

    void decode(const Ort::Value &encoded, int64_t valid) {
        auto info = encoded.GetTensorTypeAndShapeInfo();
        auto shape = info.GetShape();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || shape.size() != 3 ||
            shape[0] != 1 || shape[1] != width || valid < 0 || valid > shape[2] || valid > melChunk / 4)
            throw std::runtime_error("Unexpected GigaAM streaming encoder output");
        const auto *encodedData = encoded.GetTensorData<float>();
        for (int64_t t = 0; t < valid; ++t) {
            for (int d = 0; d < width; ++d) frame[d] = encodedData[d * shape[2] + t];
            if (!prediction) predict(blank);
            for (int n = 0; n < maxSymbolsPerFrame; ++n) {
                checkCancellation(cancelled);
                std::vector<Ort::Value> input;
                input.emplace_back(tensor(frame.data(), width, {1, width, 1}));
                input.emplace_back(tensor(prediction.GetTensorMutableData<float>(), predictorWidth, {1, predictorWidth, 1}));
                auto result = joiner.run(options, input);
                auto scores = result[0].GetTensorTypeAndShapeInfo();
                if (scores.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || scores.GetElementCount() != pieces.size() + 1)
                    throw std::runtime_error("Unexpected GigaAM RNN-T joint output");
                const auto *logits = result[0].GetTensorData<float>();
                int token = static_cast<int>(std::max_element(logits, logits + blank + 1) - logits);
                if (token == blank) break;
                text += pieces[token];
                predict(token);
            }
        }
    }

    void step(int64_t frames) {
        auto features = mel.compute(pending.data(), static_cast<int>(pending.size()), frames, cancelled);
        if (frames < melChunk) {
            // EOF: the physical graph input is fixed, but padded zeros are not valid mel frames.
            std::vector<float> padded(melBins * melChunk);
            for (int bin = 0; bin < melBins; ++bin)
                std::copy_n(features.data() + bin * frames, frames, padded.data() + bin * melChunk);
            features.swap(padded);
        }
        std::vector<Ort::Value> inputs;
        inputs.emplace_back(tensor(features.data(), features.size(), {1, melBins, melChunk}));
        inputs.emplace_back(tensor(&frames, 1, {1}));
        auto front = frontend.advance(options, std::move(inputs), frontendState, 2);
        checkCancellation(cancelled);
        if (coreML) {
            int64_t valid = 0;
            auto encoded = coreML->run(front[0], outputLength(front[1]), valid, language);
            checkCancellation(cancelled);
            decode(encoded, valid);
            return;
        }
        int64_t context = melChunk / 4;
        if (encoder->usesDynamicContext()) front.emplace_back(tensor(&context, 1, {1}));
        Ort::Value conditioning{nullptr};
        if (blank == multilingualBlank) conditioning = tensor(language.data(), language.size(), {1, languageSlots});
        auto encoded = encoder->advance(options, std::move(front), encoderState, 2, std::move(conditioning));
        decode(encoded[0], outputLength(encoded[1]));
    }

public:
    GigaAMStream(const char *frontPath, const char *stepPath, const char *decoderPath, const char *jointPath,
                 const char *tokenizerPath, int threads, bool cpuOnly)
        : frontend(frontPath, threads, 6, 6), decoder(decoderPath, threads, 3, 3),
          joiner(jointPath, threads, 2, 1), pieces(readVocabulary(tokenizerPath)),
          blank(static_cast<int>(pieces.size())), width(blank == multilingualBlank ? 1024 : 768),
          maxSymbolsPerFrame(blank == multilingualBlank ? 3 : 10), frame(width) {
        if (blank != v4Blank && blank != multilingualBlank) throw std::runtime_error("Wrong GigaAM streaming tokenizer");
        const std::string path(stepPath);
        if (path.size() >= 9 && path.compare(path.size() - 9, 9, ".mlmodelc") == 0) {
            coreML = std::make_unique<GigaAMStreamCoreML>(stepPath, cpuOnly);
            if (coreML->isConditioned() != (blank == multilingualBlank))
                throw std::runtime_error("Mismatched GigaAM Core ML encoder and tokenizer");
        } else {
            encoder = std::make_unique<StreamGraph>(stepPath, threads);
            encoder->validateEncoder(blank == multilingualBlank);
        }
        pending.reserve(packetSamples);
    }

    void setPredictor(void *context, CoreMLPredictor callback) {
        if (coreML) coreML->setPredictor(context, callback);
    }

    void abort(bool value) {
        cancelled.store(value);
        try {
            if (value) options.SetTerminate();
            else options.UnsetTerminate();
        } catch (const Ort::Exception &error) {
            std::fprintf(stderr, "Keyboop GigaAM stream abort: %s\n", error.what());
        }
    }

    void clearState() {
        pending.clear();
        frontendState.clear();
        encoderState.clear();
        decoderState.clear();
        prediction = Ort::Value{nullptr};
        if (coreML) coreML->clear();
    }

    void reset() {
        active = false;
        finished = false;
        text.clear();
        clearState();
    }

    bool begin(uint32_t languageMask) {
        reset();
        language = languageVector(languageMask);
        if (cancelled.load()) return false;
        try {
            if (coreML) coreML->reset();
            active = !cancelled.load();
        } catch (const std::exception &error) {
            std::fprintf(stderr, "Keyboop GigaAM stream begin: %s\n", error.what());
        }
        return active;
    }

    const char *process(const float *pcm, int count, bool final) {
        if (finished && final && !cancelled.load()) return text.c_str();
        if (!active || cancelled.load() || count < 0 || (count && !pcm)) return nullptr;
        try {
            while (count > 0) {
                checkCancellation(cancelled);
                int n = std::min(count, packetSamples - static_cast<int>(pending.size()));
                pending.insert(pending.end(), pcm, pcm + n);
                pcm += n;
                count -= n;
                if (pending.size() == packetSamples) {
                    step(melChunk);
                    std::copy_n(pending.end() - (windowSize - hopSize), windowSize - hopSize, pending.begin());
                    pending.resize(windowSize - hopSize);
                }
            }
            if (final) {
                if (pending.size() >= windowSize)
                    step(1 + (static_cast<int>(pending.size()) - windowSize) / hopSize);
                clearState();
                finished = true;
                active = false;
            }
            checkCancellation(cancelled);
            return text.c_str();
        } catch (const std::exception &error) {
            active = false;
            finished = false;
            clearState();
            if (!cancelled.load()) std::fprintf(stderr, "Keyboop GigaAM stream: %s\n", error.what());
            return nullptr;
        }
    }
};
