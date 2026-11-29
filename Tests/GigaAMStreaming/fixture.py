"""Small stateful ONNX and SentencePiece fixtures, generated with the Python standard library.

Every group of four complete mel frames produces a distinct token. Its ID records the
frontend cache, encoder position and whether that group's first frame contains sound.
The predictor remembers the last token, so the joiner emits it once, then emits blank.
"""
import struct


def varint(value):
    out = bytearray()
    while value >= 128:
        out.append(128 | (value & 127))
        value >>= 7
    out.append(value)
    return bytes(out)


def number(field, value):
    return varint(field << 3) + varint(value)


def field(number, value):
    if isinstance(value, str):
        value = value.encode()
    return varint(number << 3 | 2) + varint(len(value)) + value


FLOAT, INT64 = 1, 7


def tensor_type(name, dtype, dims):
    shape = b''.join(field(1, number(1, d)) for d in dims)
    tensor = number(1, dtype) + field(2, shape)
    return field(1, name) + field(2, field(1, tensor))


def tensor(name, dtype, dims, values):
    raw = struct.pack('<' + str(len(values)) + ('q' if dtype == INT64 else 'f'), *values)
    return b''.join(number(1, d) for d in dims) + number(2, dtype) + field(8, name) + field(9, raw)


def node(op, inputs, output, **attributes):
    data = b''.join(field(1, name) for name in inputs) + field(2, output) + field(4, op)
    for key, value in attributes.items():
        if isinstance(value, int):  # ONNX AttributeProto.INT
            attr = number(3, value) + number(20, 2)
        else:  # INTS
            attr = b''.join(number(8, v) for v in value) + number(20, 7)
        data += field(5, field(1, key) + attr)
    return data


def save(path, inputs, outputs, nodes, constants=()):
    graph = field(2, path.stem)
    for tag, records in ((1, nodes), (5, constants), (11, inputs), (12, outputs)):
        graph += b''.join(field(tag, r) for r in records)
    path.write_bytes(number(1, 9) + field(7, graph) + field(8, number(2, 17)))


def cache(prefix, count, updates):
    names = [f'{prefix}{i}' for i in range(count)]
    ins = [tensor_type(name, INT64, [1]) for name in names]
    outs = [tensor_type(name + '_out', INT64, [1]) for name in names]
    nodes = [node('Add', [name, updates[i]], name + '_out') if i in updates else
             node('Identity', [name], name + '_out') for i, name in enumerate(names)]
    return ins, outs, nodes


def create(directory):
    f = [directory / f'{name}.onnx' for name in ('frontend', 'step', 'decoder', 'joint')]
    sp = directory / 'tokens.model'
    length = tensor_type('length', INT64, [1])
    feature_shape = [1, 16, 768]
    features = tensor_type('features', FLOAT, feature_shape)
    valid = tensor_type('valid', INT64, [1])
    ins, outs, update = cache('f', 4, {0: 'stride'})
    save(f[0], [tensor_type('mel', FLOAT, [1, 64, 64]), length] + ins, [features, valid] + outs, [
        node('GatherND', ['mel', 'indices'], 'sample'),
        node('Greater', ['sample', 'threshold'], 'audible'),
        node('Cast', ['audible'], 'bits', to=INT64),
        node('Mul', ['bits', 'flag'], 'energy'),
        node('Add', ['energy', 'frame_ids'], 'ids'),
        node('Add', ['ids', 'f0'], 'cached_ids'),
        node('Cast', ['cached_ids'], 'float_ids', to=FLOAT),
        node('Reshape', ['float_ids', 'column'], 'column_ids'),
        node('Expand', ['column_ids', 'output_shape'], 'features'),
        node('Add', ['length', 'three'], 'rounded'),
        node('Div', ['rounded', 'four'], 'valid'),
    ] + update, [
        tensor('indices', INT64, [16, 3], [x for t in range(16) for x in (0, 0, 4 * t)]),
        tensor('threshold', FLOAT, [], [-8.0]), tensor('flag', INT64, [1], [128]),
        tensor('frame_ids', INT64, [16], range(1, 17)), tensor('stride', INT64, [1], [32]),
        tensor('three', INT64, [1], [3]), tensor('four', INT64, [1], [4]),
        tensor('column', INT64, [3], [1, 16, 1]), tensor('output_shape', INT64, [3], feature_shape),
    ])

    ins, outs, update = cache('s', 56, {0: 'valid'})
    save(f[1], [features, valid] + ins, [tensor_type('encoded', FLOAT, [1, 768, 16]), length] + outs, [
        node('Transpose', ['features'], 'frames', perm=[0, 2, 1]),
        node('Cast', ['s0'], 'position', to=FLOAT), node('Add', ['frames', 'position'], 'encoded'),
        node('Identity', ['valid'], 'length'),
    ] + update)

    ins, outs, update = cache('p', 2, {})
    save(f[2], [tensor_type('token', INT64, [1, 1])] + ins,
         [tensor_type('prediction', FLOAT, [1, 320, 1])] + outs, [
             node('Cast', ['token'], 'id', to=FLOAT),
             node('Expand', ['id', 'shape'], 'prediction'),
         ] + update, [tensor('shape', INT64, [3], [1, 320, 1])])

    save(f[3], [tensor_type('frame', FLOAT, [1, 768, 1]), tensor_type('prediction', FLOAT, [1, 320, 1])],
         [tensor_type('logits', FLOAT, [1025])], [
             node('ReduceMax', ['frame'], 'target', keepdims=0),
             node('ReduceMax', ['prediction'], 'last', keepdims=0),
             node('Equal', ['target', 'last'], 'repeat'),
             node('Where', ['repeat', 'blank', 'target'], 'chosen'),
             node('Equal', ['vocab', 'chosen'], 'scores'),
             node('Cast', ['scores'], 'logits', to=FLOAT),
         ], [tensor('blank', FLOAT, [], [1024]), tensor('vocab', FLOAT, [1025], range(1025))])

    sp.write_bytes(b''.join(field(1, field(1, f't{i};')) for i in range(1024)))
    return [*f, sp]
