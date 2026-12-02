"""DiscImage single-raw-file TOC rules, restricted to the RTL contract.

BOM handling and rejection of gaps/duplicate INDEX 00 are contract extensions:
Rust itself does not strip BOM, accepts PREGAP and overwrites duplicate indexes.
No filesystem access is needed: the caller supplies the raw image sector count.
"""
import re


def parse_msf(value):
    parts = value.split(':')
    if len(parts) != 3 or any(not re.fullmatch(r'\d+', p) for p in parts):
        raise ValueError('bad time')
    m, s, f = map(int, parts)
    if s >= 60 or f >= 75:
        raise ValueError('bad time')
    return (m * 60 + s) * 75 + f


def msf_bcd(lba):
    def bcd(n):
        return (n // 10) * 16 + n % 10
    return bcd(min(lba // 4500, 99)) << 16 | bcd(lba // 75 % 60) << 8 | bcd(lba % 75)


def toc(text, sectors):
    """Return the compared address->word mapping, or None for a rejected sheet."""
    tracks, pending, files = [], None, 0

    def finish():
        if pending is None:
            return
        if 1 not in pending['indexes']:
            raise ValueError('missing INDEX 01')
        indexes = pending['indexes']
        start = indexes.get(0, indexes[1]) + 150
        if indexes.get(0, 0) > indexes[1] or (tracks and start <= tracks[-1][0]):
            raise ValueError('track order')
        tracks.append((start, indexes[1] + 150, pending['audio']))

    try:
        for line in text.decode('utf-8-sig').splitlines():
            parts = line.strip().split(None, 1)
            if not parts:
                continue
            key, rest = parts[0].upper(), parts[1] if len(parts) == 2 else ''
            if key == 'FILE':
                files += 1
                if files != 1 or pending is not None or not re.fullmatch(r'("[^"]*"|\S+)\s+BINARY', rest, re.I):
                    raise ValueError('FILE')
            elif key == 'TRACK':
                finish()
                number, mode = rest.split()
                mode = mode.upper()
                if files != 1 or int(number) != len(tracks) + 1 or len(tracks) >= 99 or mode not in ('AUDIO', 'MODE1/2352', 'MODE2/2352'):
                    raise ValueError('TRACK')
                pending = {'audio': mode == 'AUDIO', 'indexes': {}}
            elif key == 'INDEX':
                if pending is None:
                    raise ValueError('INDEX outside track')
                index, time = rest.split()
                index, sector = int(index), parse_msf(time)
                if sector >= sectors:
                    raise ValueError('INDEX past image')
                if index in (0, 1):
                    if index in pending['indexes']:
                        raise ValueError('duplicate INDEX')
                    pending['indexes'][index] = sector
            elif key in ('PREGAP', 'POSTGAP'):
                raise ValueError('gap')
        finish()
        if not tracks or sectors <= 0 or sectors + 150 > 0xffffffff:
            raise ValueError('empty image/sheet')
    except (ValueError, UnicodeError):
        return None
    count = len(tracks)
    words = {0: count | ((count // 10 * 16 + count % 10) << 8), 1: sectors + 150}
    for n, (start, index1, audio) in enumerate(tracks):
        words.update({4 + 4*n: start, 6 + 4*n: index1, 7 + 4*n: msf_bcd(index1) | (int(audio) << 31)})
    return words
