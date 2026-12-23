#!/usr/bin/env python3
"""Prove the bundled Open Source Licences still carry every original text exactly.

Licence bodies that repeat byte for byte are stored once (the manifest's
"texts"). An entry's notice file keeps everything else from its original file,
with the shared body replaced by one marker line. Putting the shared text back
in place of the marker must reproduce the original file byte for byte.

ORIGINALS holds the SHA-256 and size of each file as bundled before the split
(the 35 files in iosApp/Resources/OpenSourceLicenses at the commit that first
listed every shipped library). The ThumbHash entry records that file after its
Vivid-written header lines were corrected. When Lucid Engine replaced the
previous engine package, the OpenSSL entry was removed, mpv and FFmpeg moved to
their LGPL texts, and the other engine libraries' Vivid-written header lines
were updated; their upstream texts are unchanged. When the app moved to Lucid
Engine 0.1.0, which builds every library from upstream source, only the
engine libraries' Vivid-written header lines changed again (how each is built,
its patches and the pipeline commit). Later, the Rust standard library notice
gained the MIT texts of the crates.io crates built into it, and notices for
the bundled Jellyfin logo (CC BY-SA 4.0) and Seerr icon (MIT) were added.
The uchardet notice was renamed after the licence Vivid uses it under, LGPL 2.1
or later, and its Vivid-written header lines now say so; upstream's COPYING
in it, with all three of uchardet's licence texts, is unchanged.
The Silo Apple entry is a Vivid-written notice crediting the portions derived
from Silo Apple, followed by its App Store exception and AGPL-3.0 text exactly
as published at the revision Vivid started from.
When the app moved to Lucid Engine 0.2.0, the engine libraries' Vivid-written
header lines changed again (the release and the pipeline commit) and the
Silo direct-connection engine's notice was added: Vivid-written header lines,
then each Go module's licence files exactly as in its module zip, and Go's
own from the pinned toolchain.
When the app moved to Lucid Engine 0.3.0, the engine libraries' and the Silo
direct-connection engine's Vivid-written header lines changed again (the
release and the pipeline commit). Every other line stayed the same.
Lucid Engine 0.4.0 drops Little CMS, MoltenVK, shaderc, libbluray and their
exclusive dependencies. The remaining notices update Vivid's headers and
shunpike's module version. libplacebo still needs Vulkan-Headers with Vulkan
disabled. The upstream licence and notice texts are unchanged.
Lucid Engine 0.4.1 and 0.5.0 change only the release and pipeline commit in
Vivid's headers.
README.txt is Vivid's own overview, which changes with the docs, so it is only
checked for presence. When a licence file changes deliberately (for example a
library update), update its entry here with the hash this script prints for
the reconstructed file.

Run: python3 scripts/tests/licence-texts-tests.py [--against <git revision>]
--against also compares each reconstruction with that revision's file.
"""
import hashlib
import json
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
folder = root / 'iosApp/Resources/OpenSourceLicenses'
manifest_path = folder / 'licences.json'

ORIGINALS = {
    "CollectionHStack-MIT.txt": ("15b4a276eedf002db591914c38370c999d6ff705001a0f6dcb76d605395d5637", 1626),
    "DifferenceKit-Apache-2.0.txt": ("b68a29426b9fc7ec32083b034ed6536ac00bb05dabc2a65f87a628e53f33270b", 12048),
    "FFmpeg-LGPL-2.1-or-later.txt": ("69c94fdfa76410ac59ac58c950a273360e1cf3aa13333cbeb1ab1f827192b7d4", 39271),
    "FreeType-FTL.txt": ("9347d6f66a3a5303454a7ef935f828b925d7beeb5b4f8f480aee1ccc94a00b17", 15666),
    "FriBidi-LGPL-2.1.txt": ("c6209bde0d36c17d6a000e3d304e1e6793a9af4331d5766f5a8c50e629307dc9", 27081),
    "HarfBuzz-MIT.txt": ("6a8b5e72f11ecf4e9c086a8a66f0dc386b77f028722a0c933b28f25e61eb58c1", 4200),
    "Jellyfin-Logo-CC-BY-SA-4.0.txt": ("624e42e310cf4e501b5e41b92c85cf52dc8a0bcb98246f8627886e4454bb3f34", 21462),
    "Rust-Standard-Library-MIT.txt": ("f3397a6e229b7b64dd1e79dc47a5ad3e692832c6c94ce806fe7778368df9aff9", 19918),
    "Seerr-Icon-MIT.txt": ("015b031dd7f8d5b70cc5038da6ab4c22c2d89daad264b2a134b119c9feac3b95", 2160),
    "Silo-Apple-AGPL-3.0-or-later.txt": ("3575d340a9e6003bb00259bdad38bede4ac6eb7896a239ce58a8a74a401bdf64", 35244),
    "Silo-Direct-Engine-Multiple.txt": ("0e877530c15b248358167f3c0026b1f1c5b5fef5e82b209ddaeca41a1de11ba2", 162544),
    "ThumbHash-MIT.txt": ("c3848c6ae5964087a2a7c73de48d47d713f641319beebc74d243652614d8d65b", 1721),
    "Vivid-Apache-2.0.txt": ("cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30", 11358),
    "Vivid-Apple-Distribution.txt": ("0e34a96aa82d61d38a37721f23825f1e2a76d08d85c0b92bd199c83f167f00fd", 4930),
    "Vivid-GPL-3.0.txt": ("3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986", 35149),
    "Vulkan-Headers-MIT.txt": ("825a5622ceefc1dab5ce204f609d5c26e12216477e4950a2c5ec41bffd9dc4d2", 2507),
    "dav1d-BSD-2-Clause.txt": ("c7fb3d718d91bdabc3ea4521e66f6027e90f1d06ce336d99169564922b1f20b8", 2088),
    "fast_float-MIT.txt": ("73aef326ccc5d476ab7d216ccbbac70040303b8ff83379224c2d56f5142f9bf1", 1759),
    "glad-CC0-1.0-Apache-2.0.txt": ("6c1aa2ce2fc8b2182a193dd7733ddfc23a5b3c971cd1041e0ce6637c0cf022af", 3978),
    "libass-ISC.txt": ("b666c42ec4ea1250182f0d682ee3c34012c5d146ca7c52a32fd6b477bd5925a9", 1662),
    "libdovi-MIT.txt": ("70ee8932620c5a0e69af9eecc142e61c0c10c58d331ac5af117726a4d3f4e681", 20428),
    "libplacebo-LGPL-2.1.txt": ("f95f70070cec0fed613fe79ed98f73e65776fd219a69670ee35dda6a511723ce", 25241),
    "libunibreak-Zlib.txt": ("f19a8b01be8e17f2db9f481442f52b057905170c62f0f9232570aabccc62b2c0", 1688),
    "mpv-LGPL-2.1-or-later.txt": ("21279915e3fdce34a50e276d178b136fb15e2c252b39ab000caba9c35c4364ee", 31854),
    "uavs3d-BSD-3-Clause.txt": ("4ef47a84dff00f581835ad5be0f35adf85195e70ff166f6bc5c771b7ff06c354", 2442),
    "uchardet-LGPL-2.1.txt": ("f0a2f235067b86318a50582a8bc418066697945d3224394f785251112f661837", 71469),
}
OVERVIEW = 'README.txt'

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
    return condition


def read(name):
    return (folder / name).read_bytes().decode('utf-8')


against = None
if len(sys.argv) == 3 and sys.argv[1] == '--against':
    against = sys.argv[2]
elif len(sys.argv) != 1:
    sys.exit(__doc__)

manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
marker_format = manifest['marker']
check('{title}' in marker_format, 'marker must contain {title}')
texts = {t['id']: t for t in manifest['texts']}
entries = manifest['entries']
check(len(texts) == len(manifest['texts']), 'shared text ids must be unique')
check(len({e['id'] for e in entries}) == len(entries), 'entry ids must be unique')
check(entries and entries[0].get('notice') == OVERVIEW, 'the overview must be the first entry')
markers = {tid: marker_format.format(title=t['title']) for tid, t in texts.items()}

# Every referenced file exists, and every bundled licence file is referenced.
referenced = {t['file'] for t in texts.values()}
for entry in entries:
    check('name' in entry, '%s has no name' % entry['id'])
    check('notice' in entry or 'text' in entry, '%s has no notice or text' % entry['id'])
    if 'text' in entry:
        check(entry['text'] in texts, '%s uses unknown text %s' % (entry['id'], entry.get('text')))
    if 'notice' in entry:
        referenced.add(entry['notice'])
for name in sorted(referenced):
    check((folder / name).is_file(), 'missing file %s' % name)
bundled = {p.name for p in folder.iterdir() if p.suffix == '.txt'}
for name in sorted(bundled - referenced):
    failures.append('bundled file %s is not in the manifest' % name)
for tid in texts:
    check(any(e.get('text') == tid for e in entries), 'shared text %s is unused' % tid)

# Shared texts and stand-alone notices must not contain any marker line.
for tid, t in texts.items():
    body = read(t['file'])
    for m in markers.values():
        check(m not in body, '%s contains a marker' % t['file'])

# Rebuild each original file from its notice and shared text.
rebuilt = {}
for entry in entries:
    notice = entry.get('notice')
    tid = entry.get('text')
    if notice and tid:
        text = read(notice)
        marker = markers[tid]
        others = [m for k, m in markers.items() if k != tid]
        lines = text.split('\n')
        if not check(lines.count(marker) == 1 and text.count(marker) == 1,
                     '%s must contain its marker once, on its own line' % notice):
            continue
        check(not any(m in text for m in others), '%s contains another text\'s marker' % notice)
        shared = read(texts[tid]['file']).strip('\n')
        rebuilt[notice] = text.replace(marker, shared, 1)
    elif notice:
        text = read(notice)
        check(not any(m in text for m in markers.values()), '%s has a marker but no shared text' % notice)
        rebuilt[notice] = text
    elif tid:
        name = texts[tid]['file']
        check(name not in rebuilt, '%s is rebuilt twice' % name)
        rebuilt[name] = read(name)

check(set(rebuilt) == set(ORIGINALS) | {OVERVIEW},
      'rebuilt files differ from the originals: missing %s, extra %s' % (
          sorted(set(ORIGINALS) - set(rebuilt)), sorted(set(rebuilt) - set(ORIGINALS) - {OVERVIEW})))
matched = 0
for name, (digest, size) in sorted(ORIGINALS.items()):
    if name not in rebuilt:
        continue
    data = rebuilt[name].encode('utf-8')
    actual = hashlib.sha256(data).hexdigest()
    if check(actual == digest and len(data) == size,
             '%s does not rebuild to its original (got %s, %d bytes)' % (name, actual, len(data))):
        matched += 1
    if against:
        path = 'iosApp/Resources/OpenSourceLicenses/' + name
        original = subprocess.run(['git', '-C', str(root), 'show', '%s:%s' % (against, path)],
                                  capture_output=True, check=True).stdout
        check(original == data, '%s differs from %s' % (name, against))

if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)

stored = sum((folder / n).stat().st_size for n in bundled)
original_total = sum(size for _, size in ORIGINALS.values())
print('%d licence files rebuild byte for byte from %d entries and %d shared texts%s'
      % (matched, len(entries), len(texts), ' (also checked against %s)' % against if against else ''))
print('stored licence text: %d bytes (originals without the overview: %d bytes)' % (stored - (folder / OVERVIEW).stat().st_size, original_total))
