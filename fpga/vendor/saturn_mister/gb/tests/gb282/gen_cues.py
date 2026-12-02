"""Deterministic cue corpus and plain-text vectors for the Verilator driver."""
import json
from pathlib import Path
import random
import sys
from ref_toc import toc


def msf(sector):
    return f'{sector // 4500:02}:{sector // 75 % 60:02}:{sector % 75:02}'


def cases():
    result = []
    def add(name, text, valid=True, sectors=300000):
        result.append((name, text.encode('utf-8'), sectors, valid))
    single = 'FILE "disc.bin" BINARY\nTRACK 01 MODE1/2352\nINDEX 01 00:00:00\n'
    redump = single + 'TRACK 02 AUDIO\nINDEX 00 01:58:00\nINDEX 01 02:00:00\n'
    add('single_data', single)
    add('redump', redump)
    add('binmerge', single + 'TRACK 02 AUDIO\nINDEX 01 02:00:00\n')
    add('crlf', redump.replace('\n', '\r\n'))
    add('tabs', redump.replace(' ', '\t').replace('"disc.bin"', '"disc.bin"'))
    add('lowercase', redump.lower())
    add('utf8_bom', '\ufeff' + redump)
    add('metadata', 'REM TRACK INDEX\nCATALOG 1234567890123\nTITLE "TRACK"\nPERFORMER "INDEX"\n' + single + 'FLAGS DCP\nISRC ABC123456789\n')
    add('filename_keywords', single.replace('disc.bin', 'my TRACK 02 INDEX 01 disc.bin'))
    add('no_final_newline', redump.rstrip('\n'))
    add('index02', single + 'INDEX 02 00:10:00\n')
    add('mode2', single.replace('MODE1', 'MODE2'))
    add('99_tracks', 'FILE "disc.bin" BINARY\n' + ''.join(f'TRACK {n:02} AUDIO\nINDEX 01 {msf((n-1)*2000)}\n' for n in range(1,100)))
    for remainder in range(4):
        text = single.rstrip('\n')
        text += ' ' * ((remainder - len(text.encode())) % 4)
        add(f'length_mod4_{remainder}', text)
    # Exercise BCD carries in seconds and minutes.
    for time in ('00:58:74', '00:59:74', '09:59:74', '59:58:01'):
        add('carry_' + time.replace(':', '_'), single.replace('00:00:00', time))
    rng = random.Random(290282)
    for n in range(240):
        count = rng.randint(1, 40)
        position = rng.randint(0, 200)
        lines = ['FILE "random TRACK INDEX image.bin" BINARY']
        for track in range(1, count+1):
            lines.append(f'TRACK {track:02} ' + (rng.choice(['MODE1/2352','MODE2/2352']) if track == 1 else 'AUDIO'))
            if rng.randrange(2):
                lines.append('INDEX 00 ' + msf(position))
                position += rng.randint(0, 300)
            lines.append('INDEX 01 ' + msf(position))
            if rng.randrange(3) == 0:
                lines.append('INDEX 02 ' + msf(position + 10))
            position += rng.randint(400, 4000)
        text = rng.choice(['\n','\r\n']).join(lines)
        if rng.randrange(2): text += '\n'
        if rng.randrange(2): text = text.lower()
        if rng.randrange(2): text = text.replace(' ', '\t')
        add(f'random_{n:03}', text)
    add('second_file', single + 'FILE "other.bin" BINARY\n', False)
    for key in ('PREGAP', 'POSTGAP'):
        add(key.lower(), single + key + ' 00:02:00\n', False)
    add('cooked', single.replace('2352','2048'), False)
    add('missing_index1', 'FILE "d.bin" BINARY\nTRACK 01 AUDIO\n', False)
    add('index_before_track', 'FILE "d.bin" BINARY\nINDEX 01 00:00:00\n', False)
    add('track_before_file', 'TRACK 01 AUDIO\nINDEX 01 00:00:00\n', False)
    add('100_tracks', 'FILE "d.bin" BINARY\n' + ''.join(f'TRACK {n:02} AUDIO\nINDEX 01 {msf(n*1000)}\n' for n in range(1,101)), False)
    for name, time in [('seconds60','00:60:00'),('frames75','00:00:75'),('truncated','12:34')]:
        add(name, single.replace('00:00:00', time), False)
    add('duplicate_index0', 'FILE "d.bin" BINARY\nTRACK 01 AUDIO\nINDEX 00 00:00:00\nINDEX 00 00:00:00\nINDEX 01 00:00:00\n', False)
    add('empty', '', False)
    return result


def main(destination):
    root = Path(destination)
    root.mkdir(parents=True, exist_ok=True)
    manifest = []
    with (root / 'vectors.txt').open('w') as stream:
        corpus = cases()
        stream.write(f'{len(corpus)}\n')
        for name, text, sectors, valid in corpus:
            words = toc(text, sectors)
            assert (words is not None) == valid, name
            (root / (name + '.cue')).write_bytes(text)
            manifest.append({'name':name, 'valid':valid, 'sectors':sectors, 'words':words})
            stream.write(f'{name} {sectors} {int(valid)} {len(text)} {len(words or {})}\n')
            stream.write(' '.join(str(b) for b in text) + '\n')
            for address, word in (words or {}).items():
                stream.write(f'{address} {word}\n')
    (root / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    main(sys.argv[1])
