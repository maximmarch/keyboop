"""Exercise the native streaming ABI in the built app. Requires only Python 3.

run.py LIBRARY                              # both deterministic 640 ms CPU graph sets
run.py LIBRARY --models DIR --pcm FILE      # published v4 640 ms, mono float32 LE at 16 kHz
run.py LIBRARY --models DIR --multilingual --language ru-en --wav FILE  # installed Multilingual v2
"""
import argparse
from array import array
import ctypes as c
import math
import os
from pathlib import Path
import re
import tempfile
import wave

from fixture import create


class Stream:
    def __init__(self, library, paths, cpu_only):
        self.lib = c.CDLL(str(library.resolve()))
        handle, floats, string = c.c_void_p, c.POINTER(c.c_float), c.c_char_p
        signatures = {
            'open': ([string] * 5 + [c.c_int, c.c_bool], handle),
            'begin': ([handle], c.c_bool), 'reset': ([handle], None),
            'begin_with_language_mask': ([handle, c.c_uint32], c.c_bool),
            'feed': ([handle, floats, c.c_int], string),
            'finish': ([handle], string), 'abort': ([handle, c.c_bool], None),
            'close': ([handle], None),
        }
        for name, (args, result) in signatures.items():
            symbol = getattr(self.lib, 'keyboop_gigaam_stream_' + name)
            symbol.argtypes, symbol.restype = args, result
            setattr(self, name, symbol)
        self.handle = self.open(*(os.fsencode(path) for path in paths), 2, cpu_only)
        assert self.handle, 'stream_open failed'

    def packet(self, pcm, start, count):
        at = c.cast(c.byref(pcm, start * c.sizeof(c.c_float)), c.POINTER(c.c_float))
        return self.feed(self.handle, at, count)

    def start(self, mask):
        if mask is None:
            return self.begin(self.handle)
        return self.begin_with_language_mask(self.handle, mask)

    def transcript(self, pcm, sizes, mask=None):
        h = self.handle
        assert self.start(mask), 'stream_begin failed'
        pos = i = 0
        partial = b''
        while pos < len(pcm):
            n = min(sizes[i % len(sizes)], len(pcm) - pos)
            new = self.packet(pcm, pos, n)
            assert new is not None and new.startswith(partial), (pos, n, partial, new)
            partial = new
            pos += n
            i += 1
        final = self.finish(h)
        assert final is not None and final.startswith(partial), (partial, final)
        assert self.finish(h) == final, 'second EOF changed the transcript'
        assert self.feed(h, None, 0) is None, 'accepted audio after EOF'
        return partial, final


def verify_packets(stream, pcm, mask=None):
    # Coalesced audio, upstream's 100/400/640 ms examples and fragmented microphone callbacks.
    _, reference = stream.transcript(pcm, [len(pcm)], mask)
    assert reference, 'empty reference transcript'
    for sizes in ([1600], [6400], [10240], [1, 159, 160, 319, 320, 4097, 10401]):
        _, final = stream.transcript(pcm, sizes, mask)
        assert final == reference, (sizes, final, reference)
    h = stream.handle
    assert stream.start(mask)
    assert stream.packet(pcm, 0, 10400) is not None
    stream.abort(h, True)
    assert stream.finish(h) is None
    assert stream.packet(pcm, 10400, 1) is None
    assert not stream.start(mask), 'begin cleared an outstanding cancellation'
    stream.reset(h)
    assert not stream.start(mask), 'reset cleared an outstanding cancellation'
    stream.abort(h, False)
    assert stream.transcript(pcm, [3072], mask)[1] == reference, 'cache survived cancellation'
    return reference


def synthetic(stream):
    # Alternate silence and a low tone by encoded-frame groups, aligned with the hop.
    def pcm(count):
        return (c.c_float * count)(*(
            0.6 * math.sin(2 * math.pi * 80 * i / 16000) if i // 640 % 2 else 0
            for i in range(count)
        ))

    for count in (0, 1, 159, 319, 320, 479, 480, 10399, 10400, 10559, 10560, 20639, 20640, 20800):
        partial, final = stream.transcript(pcm(count), [997])
        frames = max(0, (count - 320) // 160 + 1)
        live = 16 * (frames // 64)
        # The first mel frame of each encoder group lies fully inside a tone/silence block.
        # Every full chunk advances frontend state by 32 and encoder position by 16.
        expected = [1 + t % 16 + 48 * (t // 16) + 128 * (t % 2) for t in range((frames + 3) // 4)]
        ids = [int(x) for x in re.findall(rb't(\d+);', final)]
        assert ids == expected, (count, ids, expected)
        assert partial.count(b';') == live, (count, partial)
    reference = verify_packets(stream, pcm(22357))
    print(f'Native GigaAM streaming verified across 14 EOF boundaries and 5 packet layouts ({reference.count(b";")} tokens).')


def synthetic_multilingual(stream):
    # The encoder deliberately speaks different sentences depending on its 32 language slots.
    # The 17th and 18th tokens complete the last word and add its punctuation only at EOF.
    pcm = (c.c_float * 11200)()
    auto = '▁В▁проекте▁Keyboop,▁добавили▁живой▁текст.▁Концовк'.encode()
    mixed = '▁We▁собрали▁test-suite,▁а▁слово▁сохранили.▁Keybo'.encode()
    for mask, partial, suffix in ((1, auto, 'а!'.encode()), (6, mixed, b'op!')):
        assert verify_packets(stream, pcm, mask) == partial + suffix
        for count, tail in ((10400, b''), (10559, b''), (10560, suffix[:-1]), (11200, suffix)):
            live, final = stream.transcript((c.c_float * count)(), [983], mask)
            assert (live, final) == (partial, partial + tail), (mask, count, live, final)

    # Start a new utterance on the same handle in a different language, even after an abort.
    for mask, first in ((2, b't257;'), (4, b't769;' * 3), (None, '▁В'.encode())):
        _, final = stream.transcript((c.c_float * 320)(), [137], mask)
        assert final == first, (mask, first, final)
    print('Native Multilingual v2 CPU streaming verified across word endings, EOF, auto/ru/en/ru-en and resets.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('library', type=Path)
    parser.add_argument('--models', type=Path, help='published rnnt-streaming-640ms directory')
    parser.add_argument('--multilingual', action='store_true', help='use an installed Multilingual v2 streaming directory')
    parser.add_argument('--language', choices=('auto', 'ru', 'en', 'ru-en'), help='language hint for a real multilingual test')
    audio = parser.add_mutually_exclusive_group()
    audio.add_argument('--pcm', type=Path, help='float32 little-endian mono, 16 kHz')
    audio.add_argument('--wav', type=Path, help='16-bit PCM WAV, mono, 16 kHz')
    parser.add_argument('--encoder', type=Path, help='override step graph, e.g. the compiled Core ML model')
    parser.add_argument('--cpu-only', action='store_true', help='CPU-only Core ML execution')
    parser.add_argument('--expect', help='expected UTF-8 transcript for the speech file')
    args = parser.parse_args()
    if bool(args.models) != bool(args.pcm or args.wav) or ((args.encoder or args.expect or args.multilingual) and not args.models):
        parser.error('use --models with --pcm or --wav for real models')
    if args.language and not args.multilingual:
        parser.error('--language requires --multilingual')
    if not args.models:
        with tempfile.TemporaryDirectory() as temp:
            for multilingual, check in ((False, synthetic), (True, synthetic_multilingual)):
                directory = Path(temp) / ('multi' if multilingual else 'v4')
                directory.mkdir()
                stream = Stream(args.library, create(directory, multilingual=multilingual), cpu_only=True)
                try:
                    check(stream)
                finally:
                    stream.close(stream.handle)
        return
    if args.multilingual:
        names = ['frontend.onnx', 'encoder.onnx', 'decoder.onnx', 'joint.onnx', 'tokenizer.model']
    else:
        names = ['v4_rnnt_640ms_' + name for name in (
            'stream_frontend.onnx', 'stream_step.int8.onnx', 'e2e_decoder.onnx', 'e2e_joint.onnx', 'e2e_tokenizer.model')]
    paths = [args.models / name for name in names]
    if args.encoder:
        paths[1] = args.encoder
    if args.wav:
        with wave.open(str(args.wav), 'rb') as wav:
            assert (wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) == (16000, 1, 2)
            raw = array('h', wav.readframes(wav.getnframes()))
            data = array('f', (sample / 32768 for sample in raw)).tobytes()
    else:
        data = args.pcm.read_bytes()
    assert len(data) % 4 == 0 and len(data) > 10400 * 4, 'PCM must contain more than one model chunk'
    pcm = (c.c_float * (len(data) // 4)).from_buffer_copy(data)
    mask = {'auto': 1, 'ru': 2, 'en': 4, 'ru-en': 6}[args.language or 'auto'] if args.multilingual else None
    stream = Stream(args.library, paths, args.cpu_only)
    try:
        final = verify_packets(stream, pcm, mask).decode().replace('▁', ' ').strip()
        if args.expect:
            assert final == args.expect, (final, args.expect)
        print('Real-weight packet and cancellation parity:', final)
    finally:
        stream.close(stream.handle)


if __name__ == '__main__':
    main()
