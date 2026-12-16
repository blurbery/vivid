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
release and the pipeline commit); every other line is unchanged.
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
    "FFmpeg-LGPL-2.1-or-later.txt": ("9044029cc6ec2337b508b9c1b6a11ec3e630dcd1fde7e61cd399d4cf23d9856f", 39271),
    "FreeType-FTL.txt": ("12f8c47e5e51ebeeb5d51f0b50beb8b2b98f67ce0ebcc527d694334b2e7ff681", 15666),
    "FriBidi-LGPL-2.1.txt": ("a855f58ffbd25e1a3e703506b752595e828c690d8d0e0e90ea92dce36c74fc63", 27081),
    "HarfBuzz-MIT.txt": ("65ee05a5ae2447dd55c7b009891ea56ac71b91aefee5dc6b2c37b0e90ec1b935", 4200),
    "Jellyfin-Logo-CC-BY-SA-4.0.txt": ("624e42e310cf4e501b5e41b92c85cf52dc8a0bcb98246f8627886e4454bb3f34", 21462),
    "LittleCMS-MIT.txt": ("a51b7b62b320cbceacfe81ed865a18331f3159bf1459c68d67d01f34bbb8c3de", 1711),
    "MoltenVK-Apache-2.0.txt": ("ee7a1be2c68a45829c873e008eb90dad76df66d12b917349db225a9dd5679617", 12201),
    "Rust-Standard-Library-MIT.txt": ("81c6b22428795c8aaa8f04f70508801064efeb779b0d2e5c838eaf16097add8d", 19918),
    "SPIRV-Cross-Apache-2.0.txt": ("fb9b07689f16dd2f26bb823b304f866c3510b26cbf9882be78f115e473e16de2", 13751),
    "SPIRV-Headers-MIT.txt": ("53f637fa9add95006c58844267eeda7cb3ec8afda9b57ba27235a571e0292ee8", 24230),
    "SPIRV-Tools-Apache-2.0.txt": ("b03185cd87802fe40144ff4e75251c20a8c1dce90c4a2e27911f2a0a1f1fd223", 12065),
    "Seerr-Icon-MIT.txt": ("015b031dd7f8d5b70cc5038da6ab4c22c2d89daad264b2a134b119c9feac3b95", 2160),
    "Silo-Apple-AGPL-3.0-or-later.txt": ("3575d340a9e6003bb00259bdad38bede4ac6eb7896a239ce58a8a74a401bdf64", 35244),
    "Silo-Direct-Engine-Multiple.txt": ("d1773d9ced664ec901d139f0cbd7ca053402511b03de230dfa901ca73aae13a4", 162544),
    "ThumbHash-MIT.txt": ("c3848c6ae5964087a2a7c73de48d47d713f641319beebc74d243652614d8d65b", 1721),
    "Vivid-Apache-2.0.txt": ("cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30", 11358),
    "Vivid-Apple-Distribution.txt": ("0e34a96aa82d61d38a37721f23825f1e2a76d08d85c0b92bd199c83f167f00fd", 4930),
    "Vivid-GPL-3.0.txt": ("3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986", 35149),
    "Vulkan-Headers-MIT.txt": ("a3132705aff09e9570975cd6d786ed523ba3cc8b00202f87e52660354273d0f6", 2611),
    "cereal-BSD-3-Clause.txt": ("04fd5dc52f69175e833cd041b0937e82fd6e0e21d79d233fd7059081210ad6ae", 2340),
    "dav1d-BSD-2-Clause.txt": ("9af037491600ba3f679846370d5fd8aedd1b06ebf01b38980ed29d47db3366b5", 2088),
    "fast_float-MIT.txt": ("73aef326ccc5d476ab7d216ccbbac70040303b8ff83379224c2d56f5142f9bf1", 1759),
    "glad-CC0-1.0-Apache-2.0.txt": ("6c1aa2ce2fc8b2182a193dd7733ddfc23a5b3c971cd1041e0ce6637c0cf022af", 3978),
    "glslang-Multiple.txt": ("38a495842535d9fc839bf0e2506bba2234b932f13c22f07c05c9c892c037ed6d", 55653),
    "libass-ISC.txt": ("083350b0afded068424022e152c01d2f2bd3a05cbd1561ee6419d21d51524ae7", 1662),
    "libbluray-LGPL-2.1.txt": ("f1793b1a8d6f3c80130665cc4e73751af402eae7b9f1197ec3dbc81853b198ff", 25401),
    "libdovi-MIT.txt": ("4d4dc7fc0f54d84a159dd5c7e15d801d363cf806b1c67e107266dc63b0b15d2a", 20428),
    "libplacebo-LGPL-2.1.txt": ("0aa41eabc8b77327bcf31f23b62dce843e8084e84334de4049dd9ab1b41d71f7", 25231),
    "libudfread-LGPL-2.1.txt": ("a62ba659972196d4302bf2eb610de0c49d887edf3b8dd98b4aa52ed4b706821a", 27174),
    "libunibreak-Zlib.txt": ("6ae3cec699badf4e13015d1a9c3fc660218f5f08524184339fa3277be83eff3c", 1688),
    "mpv-LGPL-2.1-or-later.txt": ("caac4fba1dd205842e338a0fd460780ea571f550894a8ecd5685c6d0a7fb7213", 31854),
    "shaderc-Apache-2.0.txt": ("16bb47b1bc6cbaf16e45390d52573490e810d1186322925c09313d29a7bbe353", 12281),
    "uavs3d-BSD-3-Clause.txt": ("2d50250835317bc6758ced95abdf7ac7f6afdaf1c430f0e4fcdc2aedcc9ccfc2", 2442),
    "uchardet-LGPL-2.1.txt": ("74cc6b9db16261d9e10fb20fec1140ada2a9ac2244cfda5640da533d0e849450", 71469),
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
