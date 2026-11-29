#pragma once

#import <CoreML/CoreML.h>
#include "onnxruntime_cxx_api.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <stdexcept>
#include <vector>

// Interface of the published GigaAM-v4 640 ms FP16 encoder. The frontend and
// RNN-T decoder use ORT. Recurrent encoder outputs stay in Core ML across packets.
class GigaAMStreamCoreML {
    using Predictor = void *(*)(void *, void *, void *);
    static constexpr int frames = 16;
    static constexpr int width = 768;
    static constexpr int caches = 54;

    MLModel *model_;
    NSDictionary<NSString *, MLFeatureValue *> *state_;
    NSArray<NSString *> *cacheNames_;
    void *context_ = nullptr;
    Predictor predict_ = nullptr;

    static void require(bool ok, const char *message) {
        if (!ok) throw std::runtime_error(message);
    }

    static MLMultiArray *array(NSArray<NSNumber *> *shape, MLMultiArrayDataType type) {
        NSError *error = nil;
        MLMultiArray *result = [[MLMultiArray alloc] initWithShape:shape dataType:type error:&error];
        if (!result) throw std::runtime_error(error.localizedDescription.UTF8String ?: "Cannot allocate streaming tensor");
        return result;
    }

    static MLFeatureValue *zero(MLMultiArrayConstraint *spec) {
        MLMultiArray *value = array(spec.shape, spec.dataType);
        [value getMutableBytesWithHandler:^(void *data, NSInteger bytes, NSArray<NSNumber *> *) {
            std::memset(data, 0, bytes);
        }];
        return [MLFeatureValue featureValueWithMultiArray:value];
    }

    static bool hasShape(MLMultiArrayConstraint *spec, NSArray<NSNumber *> *shape, MLMultiArrayDataType type) {
        return spec && spec.dataType == type && [spec.shape isEqualToArray:shape];
    }

public:
    explicit GigaAMStreamCoreML(const char *compiledPath, bool cpuOnly = false) {
        @autoreleasepool {
            MLModelConfiguration *config = [MLModelConfiguration new];
            config.computeUnits = cpuOnly ? MLComputeUnitsCPUOnly : MLComputeUnitsCPUAndGPU;
            NSError *error = nil;
            NSURL *url = [NSURL fileURLWithFileSystemRepresentation:compiledPath isDirectory:YES relativeToURL:nil];
            model_ = [MLModel modelWithContentsOfURL:url configuration:config error:&error];
            if (!model_) throw std::runtime_error(error.localizedDescription.UTF8String ?: "Cannot load streaming encoder");
            auto inputs = model_.modelDescription.inputDescriptionsByName;
            auto outputs = model_.modelDescription.outputDescriptionsByName;
            require(inputs.count == caches + 4 && outputs.count == caches + 4 &&
                    hasShape(inputs[@"features"].multiArrayConstraint, @[@1, @(frames), @(width)], MLMultiArrayDataTypeFloat32) &&
                    hasShape(outputs[@"encoded"].multiArrayConstraint, @[@1, @(width), @(frames)], MLMultiArrayDataTypeFloat32),
                    "Unexpected GigaAM streaming encoder signature");
            for (NSString *key in @[@"feature_lengths", @"position", @"cache_valid"]) {
                require(hasShape(inputs[key].multiArrayConstraint, @[@1], MLMultiArrayDataTypeInt32), "Invalid streaming counter");
            }
            for (NSString *key in @[@"encoded_lengths", @"next_position", @"next_cache_valid"]) {
                require(hasShape(outputs[key].multiArrayConstraint, @[@1], MLMultiArrayDataTypeInt32), "Invalid streaming counter output");
            }
            NSMutableArray *names = [NSMutableArray arrayWithCapacity:caches];
            for (int i = 0; i < caches; ++i) {
                NSString *name = [NSString stringWithFormat:@"cache_%d", i];
                MLMultiArrayConstraint *spec = inputs[name].multiArrayConstraint;
                auto next = outputs[[@"next_" stringByAppendingString:name]].multiArrayConstraint;
                require(spec && spec.shape.count && spec.dataType == MLMultiArrayDataTypeFloat32 &&
                        hasShape(next, spec.shape, spec.dataType), "Invalid streaming cache");
                for (NSNumber *size in spec.shape) require(size.longLongValue > 0, "Invalid streaming cache dimension");
                [names addObject:name];
            }
            cacheNames_ = [names copy];
        }
    }

    void setPredictor(void *context, Predictor predict) { context_ = context; predict_ = predict; }
    void clear() { state_ = nil; }

    void reset() {
        @autoreleasepool {
            auto inputs = model_.modelDescription.inputDescriptionsByName;
            NSMutableDictionary *initial = [NSMutableDictionary dictionaryWithCapacity:caches + 2];
            for (NSString *name in cacheNames_) initial[name] = zero(inputs[name].multiArrayConstraint);
            initial[@"position"] = zero(inputs[@"position"].multiArrayConstraint);
            initial[@"cache_valid"] = zero(inputs[@"cache_valid"].multiArrayConstraint);
            state_ = initial;
        }
    }

    Ort::Value run(const Ort::Value &features, int64_t validFrames, int64_t &encodedFrames) {
        @autoreleasepool {
            const auto info = features.GetTensorTypeAndShapeInfo();
            const auto shape = info.GetShape();
            require(state_ && info.GetElementType() == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT &&
                    shape.size() == 3 && shape[0] == 1 && shape[1] >= validFrames && shape[1] <= frames &&
                    shape[2] == width && validFrames > 0, "Invalid streaming frontend output");
            MLMultiArray *packet = array(@[@1, @(frames), @(width)], MLMultiArrayDataTypeFloat32);
            const float *source = features.GetTensorData<float>();
            // Own input bytes: async Core ML may still be unwinding after the caller cancels.
            [packet getMutableBytesWithHandler:^(void *bytes, NSInteger size, NSArray<NSNumber *> *strides) {
                std::memset(bytes, 0, size);
                float *dest = static_cast<float *>(bytes);
                const auto row = strides[1].integerValue, col = strides[2].integerValue;
                for (int t = 0; t < validFrames; ++t) {
                    if (col == 1) std::copy_n(source + t * width, width, dest + t * row);
                    else for (int w = 0; w < width; ++w) dest[t * row + w * col] = source[t * width + w];
                }
            }];
            MLMultiArray *length = array(@[@1], MLMultiArrayDataTypeInt32);
            length[0] = @(validFrames);
            NSMutableDictionary *feed = [state_ mutableCopy];
            feed[@"features"] = [MLFeatureValue featureValueWithMultiArray:packet];
            feed[@"feature_lengths"] = [MLFeatureValue featureValueWithMultiArray:length];
            NSError *error = nil;
            auto inputs = [[MLDictionaryFeatureProvider alloc] initWithDictionary:feed error:&error];
            if (!inputs) throw std::runtime_error(error.localizedDescription.UTF8String ?: "Invalid streaming features");
            id<MLFeatureProvider> outputs = predict_
                ? (__bridge_transfer id<MLFeatureProvider>)predict_(context_, (__bridge void *)model_, (__bridge void *)inputs)
                : [model_ predictionFromFeatures:inputs error:&error];
            if (!outputs) throw std::runtime_error(error.localizedDescription.UTF8String ?: "Streaming prediction interrupted");

            MLMultiArray *encoded = [outputs featureValueForName:@"encoded"].multiArrayValue;
            MLMultiArray *lengthOut = [outputs featureValueForName:@"encoded_lengths"].multiArrayValue;
            require(encoded && [encoded.shape isEqualToArray:@[@1, @(width), @(frames)]] &&
                    lengthOut.count == 1, "Missing streaming encoder output");
            encodedFrames = [lengthOut[0] longLongValue];
            require(encodedFrames >= 0 && encodedFrames <= validFrames, "Invalid streaming output length");
            const int64_t outShape[] = {1, width, frames};
            Ort::AllocatorWithDefaultOptions allocator;
            auto result = Ort::Value::CreateTensor<float>(allocator, outShape, 3);
            float *dest = result.GetTensorMutableData<float>();
            [encoded getBytesWithHandler:^(const void *bytes, NSInteger) {
                const auto row = encoded.strides[1].integerValue, col = encoded.strides[2].integerValue;
                const auto *data = static_cast<const float *>(bytes);
                for (int w = 0; w < width; ++w) {
                    if (col == 1) std::copy_n(data + w * row, frames, dest + w * frames);
                    else for (int t = 0; t < frames; ++t) dest[w * frames + t] = data[w * row + t * col];
                }
            }];
            NSMutableDictionary *next = [NSMutableDictionary dictionaryWithCapacity:state_.count];
            for (NSString *key in state_) {
                auto value = [outputs featureValueForName:[@"next_" stringByAppendingString:key]];
                require(value.multiArrayValue != nil, "Missing streaming state output");
                next[key] = value;
            }
            state_ = next;
            return result;
        }
    }
};
