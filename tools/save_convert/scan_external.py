#!/usr/bin/env python3
"""Read-only Gen 4/5 Pokémon save scanner; standard library only.

Usage:
  py tools/save_convert/scan_external.py <save-file-or-folder>
  py tools/save_convert/scan_external.py <save-file-or-folder> <adapter-id>
  py tools/save_convert/scan_external.py <save-file-or-folder> --json <inventory.json>

The JSON inventory retains each Pokémon's source game and box/party location.
Adapter IDs: nds_dp, nds_pt, nds_hgss, nds_bw, nds_b2w2, 3ds_oras, switch_swsh.
"""
from __future__ import annotations

import json
import hashlib
import pathlib
import struct
import sys

SAVE_SIZE = 0x80000
ORAS_SAVE_SIZE = 0x76000
SWSH_SAVE_SIZE = 0x18764A
PK_SIZE = 136
ORDERS = [
    (0, 1, 2, 3), (0, 1, 3, 2), (0, 2, 1, 3), (0, 3, 1, 2),
    (0, 2, 3, 1), (0, 3, 2, 1), (1, 0, 2, 3), (1, 0, 3, 2),
    (2, 0, 1, 3), (3, 0, 1, 2), (2, 0, 3, 1), (3, 0, 2, 1),
    (1, 2, 0, 3), (1, 3, 0, 2), (2, 1, 0, 3), (3, 1, 0, 2),
    (2, 3, 0, 1), (3, 2, 0, 1), (1, 2, 3, 0), (1, 3, 2, 0),
    (2, 1, 3, 0), (3, 1, 2, 0), (2, 3, 1, 0), (3, 2, 1, 0),
]


def u16(data: bytes, offset: int) -> int:
    return struct.unpack_from("<H", data, offset)[0]


def u32(data: bytes, offset: int) -> int:
    return struct.unpack_from("<I", data, offset)[0]


def crc16(data: bytes) -> int:
    top = bot = 0xFF
    for byte in data:
        x = byte ^ top
        x ^= x >> 4
        top = (bot ^ (x >> 3) ^ (x << 4)) & 0xFF
        bot = (x ^ (x << 5)) & 0xFF
    return (top << 8) | bot


def checksum_pk(data: bytes) -> int:
    return sum(u16(data, i) for i in range(8, 136, 2)) & 0xFFFF


def crypt_pk(data: bytearray, seed: int) -> None:
    for offset in range(8, 136, 2):
        seed = (seed * 0x41C64E6D + 0x6073) & 0xFFFFFFFF
        value = u16(data, offset) ^ (seed >> 16)
        struct.pack_into("<H", data, offset, value)


def shuffle_pk(data: bytearray, order_index: int) -> None:
    order = ORDERS[order_index]
    current = [0, 1, 2, 3]
    for slot in range(3):
        desired = order[slot]
        found = current.index(desired, slot)
        if found != slot:
            a, b = 8 + slot * 32, 8 + found * 32
            left, right = data[a:a + 32], data[b:b + 32]
            data[a:a + 32], data[b:b + 32] = right, left
            current[slot], current[found] = current[found], current[slot]


def decode_pk(data: bytes):
    if len(data) != PK_SIZE or not any(data):
        return None
    plain = data
    if u16(plain, 6) != checksum_pk(plain):
        candidate = bytearray(data)
        pid = u32(candidate, 0)
        seed = u16(candidate, 6)
        crypt_pk(candidate, seed)
        shuffle_pk(candidate, ((pid >> 13) & 31) % 24)
        plain = bytes(candidate)
    if u16(plain, 6) != checksum_pk(plain):
        return None
    species = u16(plain, 8)
    if species == 0:
        return None
    pid, tid, sid = u32(plain, 0), u16(plain, 12), u16(plain, 14)
    shiny = (tid ^ sid ^ (pid & 0xFFFF) ^ (pid >> 16)) < 8
    return {"species": species, "shiny": shiny, "record": data.hex(), "record_format": "pk136"}


GEN4_LAYOUTS = {
    "dp": {"title": "Diamond / Pearl", "general": 0xC100, "storage": 0x121E0,
           "storage_start": 0xC100, "footer": 0x14, "party": 0x98,
           "box_base": 4, "box_stride": 0xFF0},
    "pt": {"title": "Platinum", "general": 0xCF2C, "storage": 0x121E4,
           "storage_start": 0xCF2C, "footer": 0x14, "party": 0xA0,
           "box_base": 4, "box_stride": 0xFF0},
    "hgss": {"title": "HeartGold / SoulSilver", "general": 0xF628, "storage": 0x12310,
             "storage_start": 0xF700, "footer": 0x10, "party": 0x98,
             "box_base": 0, "box_stride": 0x1000},
}


def valid_gen4_block(data: bytes, base: int, offset: int, size: int, footer: int) -> bool:
    body = data[base + offset:base + offset + size - footer]
    if len(body) != size - footer:
        return False
    return crc16(body) == u16(data, base + offset + size - 2)


def gen4_newer(data: bytes, left: int, right: int, offset: int, size: int) -> int:
    a = u32(data, left + offset + size - 0x14)
    b = u32(data, right + offset + size - 0x14)
    if a == 0xFFFFFFFF and b != 0xFFFFFFFE:
        return right
    if b == 0xFFFFFFFF and a != 0xFFFFFFFE:
        return left
    if a != b:
        return left if a > b else right
    minor_a = u32(data, left + offset + size - 0x10)
    minor_b = u32(data, right + offset + size - 0x10)
    return right if minor_b > minor_a else left


def latest_gen4_block(data: bytes, offset: int, size: int, footer: int):
    valid_a = valid_gen4_block(data, 0, offset, size, footer)
    valid_b = valid_gen4_block(data, 0x40000, offset, size, footer)
    if valid_a and valid_b:
        return gen4_newer(data, 0, 0x40000, offset, size)
    if valid_a:
        return 0
    if valid_b:
        return 0x40000
    return None


def read_gen4(data: bytes, expected: str | None):
    if len(data) != SAVE_SIZE:
        raise ValueError("Gen 4 scan expects a 512 KB raw .sav file.")
    matches = []
    for key, layout in GEN4_LAYOUTS.items():
        if expected and key != expected:
            continue
        general = latest_gen4_block(data, 0, layout["general"], layout["footer"])
        storage = latest_gen4_block(
            data, layout["storage_start"], layout["storage"], layout["footer"])
        if general is not None and storage is not None:
            matches.append((key, layout, general, storage))
    if len(matches) != 1:
        raise ValueError("Could not identify exactly one valid Gen 4 save layout.")
    key, layout, general, storage = matches[0]
    records = []
    for box in range(18):
        start = storage + layout["storage_start"] + layout["box_base"] + box * layout["box_stride"]
        for slot in range(30):
            mon = decode_pk(data[start + slot * PK_SIZE:start + (slot + 1) * PK_SIZE])
            if mon:
                records.append((mon, f"Box {box + 1}, slot {slot + 1}"))
    party_offset = general + layout["party"]
    count = min(data[party_offset - 4], 6)
    for slot in range(count):
        start = party_offset + slot * 236
        mon = decode_pk(data[start:start + PK_SIZE])
        if mon:
            records.append((mon, f"Party slot {slot + 1}"))
    return layout["title"], 4, records


GEN5_LAYOUTS = {
    "bw": {"title": "Black / White", "id": "nds_bw", "root": 0x23F00,
           "backup": 0x24000, "size": 0x23F9C},
    "b2w2": {"title": "Black 2 / White 2", "id": "nds_b2w2", "root": 0x25F00,
             "backup": 0x26000, "size": 0x25F9C},
}


def gen5_blocks(layout):
    root = layout["root"]
    blocks = [(0, 0x3E0, 0x3E2, root)]
    for box in range(24):
        offset = 0x400 + box * 0x1000
        blocks.append((offset, 0xFF0, offset + 0xFF2, root + (box + 1) * 2))
    blocks.append((0x18E00, 0x534, 0x19336, root + 0x34))
    blocks.append((root, layout["size"] - root - 0x10, root + 0x9A, root + 0x9A))
    return blocks


def valid_gen5_block(data: bytes, base: int, block) -> bool:
    offset, length, checksum_offset, mirror = block
    body = data[base + offset:base + offset + length]
    if len(body) != length:
        return False
    checksum = crc16(body)
    return checksum == u16(data, base + checksum_offset) == u16(data, base + mirror)


def gen5_state(data: bytes, layout, base: int):
    blocks = gen5_blocks(layout)
    score = sum(valid_gen5_block(data, base, block) for block in blocks)
    root = layout["root"]
    if u32(data, base + root + 0x90) != layout["size"]:
        return None
    return score, u32(data, base + root + 0x8C)


def read_gen5(data: bytes, expected: str | None):
    if len(data) != SAVE_SIZE:
        raise ValueError("Gen 5 scan expects a 512 KB raw .sav file.")
    choices = []
    for key, layout in GEN5_LAYOUTS.items():
        if expected and key != expected:
            continue
        for base in (0, layout["backup"]):
            state = gen5_state(data, layout, base)
            if state and state[0] >= 20:
                choices.append((state[1], state[0], key, layout, base))
    if not choices:
        raise ValueError("No valid Black/White or Black 2/White 2 save state found.")
    newest = choices[0]
    for candidate in choices[1:]:
        delta = (candidate[0] - newest[0]) & 0xFFFFFFFF
        if delta and delta < 0x80000000:
            newest = candidate
        elif candidate[0] == newest[0]:
            _, _, _, old_layout, old_base = newest
            _, _, _, new_layout, new_base = candidate
            length = min(old_layout["size"], new_layout["size"])
            if data[old_base:old_base + length] != data[new_base:new_base + length]:
                raise ValueError("Two different valid Gen 5 save states have the same counter.")
    _, score, key, layout, base = newest
    blocks = gen5_blocks(layout)
    records = []
    for box in range(24):
        block = blocks[box + 1]
        if not valid_gen5_block(data, base, block):
            continue
        start = base + 0x400 + box * 0x1000
        for slot in range(30):
            mon = decode_pk(data[start + slot * PK_SIZE:start + (slot + 1) * PK_SIZE])
            if mon:
                records.append((mon, f"Box {box + 1}, slot {slot + 1}"))
    party_block = blocks[25]
    if valid_gen5_block(data, base, party_block):
        count = min(data[base + 0x18E00 + 4], 6)
        for slot in range(count):
            start = base + 0x18E08 + slot * 220
            mon = decode_pk(data[start:start + PK_SIZE])
            if mon:
                records.append((mon, f"Party slot {slot + 1}"))
    return layout["title"], 5, records



def decode_gen6_pk(data: bytes):
    if len(data) != 232 or not any(data):
        return None
    plain = bytearray(data)
    pid = u32(plain, 0)
    seed = pid
    for offset in range(8, 232, 2):
        seed = (seed * 0x41C64E6D + 0x6073) & 0xFFFFFFFF
        struct.pack_into("<H", plain, offset, u16(plain, offset) ^ (seed >> 16))
    order = ORDERS[((pid >> 13) & 31) % 24]
    current = [0, 1, 2, 3]
    for slot in range(3):
        desired = order[slot]
        found = current.index(desired, slot)
        if found != slot:
            a, b = 8 + slot * 56, 8 + found * 56
            left, right = plain[a:a + 56], plain[b:b + 56]
            plain[a:a + 56], plain[b:b + 56] = right, left
            current[slot], current[found] = current[found], current[slot]
    if u16(plain, 6) != (sum(u16(plain, i) for i in range(8, 232, 2)) & 0xFFFF):
        return None
    species = u16(plain, 8)
    if species < 1 or species > 721:
        return None
    pid, tid, sid = u32(plain, 24), u16(plain, 12), u16(plain, 14)
    shiny = (tid ^ sid ^ (pid & 0xFFFF) ^ (pid >> 16)) < 16
    return {"species": species, "shiny": shiny, "record": data.hex(), "record_format": "pk6"}


def valid_3ds_block(data: bytes, block_id: int, offset: int, length: int) -> bool:
    info_base = len(data) - 0x200
    info = info_base + 0x14 + block_id * 8
    if info + 8 > len(data) or offset + length > len(data):
        return False
    return (u32(data, info) == length and u16(data, info + 4) == block_id
            and crc16(data[offset:offset + length]) == u16(data, info + 6))


def read_gen6_oras(data: bytes):
    if len(data) != ORAS_SAVE_SIZE:
        raise ValueError("Omega Ruby / Alpha Sapphire scan expects a 0x76000 decrypted save.")
    if data[-0x200 + 0x10:-0x200 + 0x14] != b"FEEB":
        raise ValueError("No Gen 6 BEEF block table found; this may be encrypted or unsupported.")
    if not valid_3ds_block(data, 18, 0x14200, 0x61C):
        raise ValueError("The ORAS party block checksum is invalid.")
    if not valid_3ds_block(data, 56, 0x33000, 0x34AD0):
        raise ValueError("The ORAS storage block checksum is invalid.")
    records = []
    box_base, box_stride, box_count, box_slots = 0x33000, 30 * 232, 31, 30
    for box in range(box_count):
        for slot in range(box_slots):
            start = box_base + box * box_stride + slot * 232
            mon = decode_gen6_pk(data[start:start + 232])
            if mon:
                records.append((mon, f"Box {box + 1}, slot {slot + 1}"))
    party_base, party_stride, party_size = 0x14200, 260, 6
    party_count = min(data[party_base + party_size * party_stride], party_size)
    for slot in range(party_count):
        start = party_base + slot * party_stride
        mon = decode_gen6_pk(data[start:start + 232])
        if mon:
            records.append((mon, f"Party slot {slot + 1}"))
    return "Omega Ruby / Alpha Sapphire", 6, records



SWSH_SAVE_SIZE = 0x18764A
SWSH_INTRO = bytes.fromhex(
    "9EC99CD70ED33C44FB9303DCEB39B42A1947E9634BA2334416BF82A2BA6355B6"
    "3D9DF24B5F7B6AB2621DC21B68E5C8B53A059000E8A8103DE2ECF00CB2ED4F6D")
SWSH_OUTRO = bytes.fromhex(
    "D6C01C598BC8B8CB46E153FC828C757513E045DF32693C75F059F8D9A25FB217"
    "E08052DBEA8973997579AFCB2E8007E6F126E0030AE66FF641BF7E59C2AE55FD")
SWSH_XORPAD = bytes.fromhex(
    "A092D10607DB32A1AE01F5C51E844FE353CA37F4A7B04DA018B7C297DA5F532B"
    "75FA4816F8D48A6F6105F4E2FD04B5A30FFC4492CB32E61BB9B12E01B056533"
    "6D2D1503DDE5B2E0E52FDDF2F7BCA6350A4675D2317C052E1A6307C2BB670365"
    "B2A276933F5637B363F269BA3ED7A5300A448B3509E14A052DE7E102B1B776E00")
SWSH_BOX_KEY, SWSH_PARTY_KEY = 0x0D66012C, 0x2985FE5D
PK8_SIZE, PK8_PARTY_SIZE, SWSH_BOXES, SWSH_SLOTS = 0x148, 0x158, 32, 30


def swsh_xorshift(seed: int):
    state = seed
    for _ in range(seed.bit_count()):
        state ^= (state << 2) & 0xFFFFFFFF
        state ^= state >> 15
        state ^= (state << 13) & 0xFFFFFFFF
        state &= 0xFFFFFFFF
    counter = 0
    while True:
        yield (state >> (counter * 8)) & 0xFF
        if counter == 3:
            state ^= (state << 2) & 0xFFFFFFFF
            state ^= state >> 15
            state ^= (state << 13) & 0xFFFFFFFF
            state &= 0xFFFFFFFF
            counter = 0
        else:
            counter += 1


def read_swsh_blocks(data: bytes) -> dict[int, bytes]:
    if len(data) != SWSH_SAVE_SIZE:
        raise ValueError("Sword / Shield scan expects a 0x18764A raw main save.")
    expected_hash = hashlib.sha256(SWSH_INTRO + data[:-32] + SWSH_OUTRO).digest()
    if expected_hash != data[-32:]:
        raise ValueError("Sword / Shield save hash is invalid or unsupported.")
    payload = bytearray(data[:-32])
    for i in range(len(payload)):
        payload[i] ^= SWSH_XORPAD[i % 0x7F]
    blocks = {}
    offset = 0
    type_sizes = {3: 1, 8: 1, 9: 2, 10: 4, 11: 8, 12: 1,
                  13: 2, 14: 4, 15: 8, 16: 4, 17: 8}
    while offset < len(payload):
        if len(payload) - offset < 5:
            raise ValueError("Sword / Shield block table is truncated.")
        key = u32(payload, offset)
        offset += 4
        stream = swsh_xorshift(key)
        kind = payload[offset] ^ next(stream)
        offset += 1
        if kind in (1, 2, 3):
            raw = b""
        elif kind in (4, 5):
            if offset + 4 > len(payload):
                raise ValueError("Sword / Shield block header is truncated.")
            count = u32(payload, offset) ^ sum(next(stream) << (8 * i) for i in range(4))
            offset += 4
            if kind == 5:
                subtype = payload[offset] ^ next(stream)
                offset += 1
                if subtype not in type_sizes:
                    raise ValueError("Sword / Shield array type is unsupported.")
                count *= type_sizes[subtype]
            if count < 0 or offset + count > len(payload):
                raise ValueError("Sword / Shield block length is invalid.")
            raw = bytes(value ^ next(stream) for value in payload[offset:offset + count])
            offset += count
        else:
            if kind not in type_sizes:
                raise ValueError("Sword / Shield block type is unsupported.")
            count = type_sizes[kind]
            raw = bytes(value ^ next(stream) for value in payload[offset:offset + count])
            offset += count
        if key in blocks:
            raise ValueError("Sword / Shield save contains duplicate block keys.")
        blocks[key] = raw
    return blocks


def decode_pk8(data: bytes):
    if len(data) not in (PK8_SIZE, PK8_PARTY_SIZE) or not any(data):
        return None
    plain = bytearray(data)
    ec = u32(plain, 0)
    seed = ec
    for offset in range(8, PK8_SIZE, 2):
        seed = (seed * 0x41C64E6D + 0x6073) & 0xFFFFFFFF
        struct.pack_into("<H", plain, offset, u16(plain, offset) ^ (seed >> 16))
    if len(plain) > PK8_SIZE:
        seed = ec
        for offset in range(PK8_SIZE, PK8_PARTY_SIZE, 2):
            seed = (seed * 0x41C64E6D + 0x6073) & 0xFFFFFFFF
            struct.pack_into("<H", plain, offset, u16(plain, offset) ^ (seed >> 16))
    order = ORDERS[((ec >> 13) & 31) % 24]
    current = [0, 1, 2, 3]
    for slot in range(3):
        desired = order[slot]
        found = current.index(desired, slot)
        if found != slot:
            a, b = 8 + slot * 80, 8 + found * 80
            left, right = plain[a:a + 80], plain[b:b + 80]
            plain[a:a + 80], plain[b:b + 80] = right, left
            current[slot], current[found] = current[found], current[slot]
    if u16(plain, 6) != (sum(u16(plain, i) for i in range(8, PK8_SIZE, 2)) & 0xFFFF):
        return None
    species = u16(plain, 8)
    if not 1 <= species <= 1025:
        return None
    pid, tid, sid = u32(plain, 0x1C), u16(plain, 0x0C), u16(plain, 0x0E)
    nickname_bytes = bytes(plain[0x58:0x72])
    nickname = nickname_bytes.decode("utf-16le", errors="ignore").split("\x00", 1)[0].strip()
    level = plain[0x148] if len(plain) > 0x148 else 0
    return {"species": species,
            "shiny": (tid ^ sid ^ (pid & 0xFFFF) ^ (pid >> 16)) < 16,
            "level": level, "nickname": nickname,
            "record": data.hex(), "record_format": "pk8"}


def read_swsh(data: bytes):
    blocks = read_swsh_blocks(data)
    box, party = blocks.get(SWSH_BOX_KEY), blocks.get(SWSH_PARTY_KEY)
    if box is None or len(box) != SWSH_BOXES * SWSH_SLOTS * PK8_PARTY_SIZE:
        raise ValueError("Sword / Shield box block is missing or has an unsupported layout.")
    if party is None or len(party) != 6 * PK8_PARTY_SIZE + 4:
        raise ValueError("Sword / Shield party block is missing or has an unsupported layout.")
    records = []
    for index in range(SWSH_BOXES * SWSH_SLOTS):
        start = index * PK8_PARTY_SIZE
        raw = box[start:start + PK8_PARTY_SIZE]
        mon = decode_pk8(raw)
        if mon:
            records.append((mon, f"Box {index // SWSH_SLOTS + 1}, slot {index % SWSH_SLOTS + 1}"))
    count = min(party[6 * PK8_PARTY_SIZE], 6)
    for slot in range(count):
        start = slot * PK8_PARTY_SIZE
        mon = decode_pk8(party[start:start + PK8_PARTY_SIZE])
        if mon:
            records.append((mon, f"Party slot {slot + 1}"))
    return "Sword / Shield", 8, records



def scan(path: pathlib.Path, adapter: str | None):
    data = path.read_bytes()
    if adapter:
        if adapter in ("nds_dp", "nds_pt", "nds_hgss"):
            title, generation, records = read_gen4(data, adapter[4:])
        elif adapter == "nds_bw":
            title, generation, records = read_gen5(data, "bw")
        elif adapter == "nds_b2w2":
            title, generation, records = read_gen5(data, "b2w2")
        elif adapter == "3ds_oras":
            title, generation, records = read_gen6_oras(data)
        elif adapter == "switch_swsh":
            title, generation, records = read_swsh(data)
        else:
            raise ValueError("Unknown adapter ID: " + adapter)
    elif len(data) == ORAS_SAVE_SIZE:
        title, generation, records = read_gen6_oras(data)
    elif len(data) == SWSH_SAVE_SIZE:
        title, generation, records = read_swsh(data)
    else:
        try:
            title, generation, records = read_gen4(data, None)
        except ValueError:
            title, generation, records = read_gen5(data, None)
    print(f"File: {path}")
    print(f"Detected: {title} (Gen {generation})")
    print(f"Found {len(records)} Pokémon (read-only scan)")
    print(" #    Species  Shiny    Location")
    shinies = 0
    for index, (mon, location) in enumerate(records, 1):
        shiny = "SHINY" if mon["shiny"] else ""
        shinies += bool(mon["shiny"])
        print(f"{index:3d}  #{mon['species']:03d}  {shiny:<7}  {location}")
    print(f"Shinies: {shinies}")
    detected_adapter = adapter or {
        "Diamond / Pearl": "nds_dp",
        "Platinum": "nds_pt",
        "HeartGold / SoulSilver": "nds_hgss",
        "Black / White": "nds_bw",
        "Black 2 / White 2": "nds_b2w2",
        "Omega Ruby / Alpha Sapphire": "3ds_oras",
        "Pokémon Sword / Shield": "switch_swsh",
    }.get(title, "scan-json")
    return {
        "source_save": str(path.resolve()),
        "source_game": title,
        "generation": generation,
        "adapter": detected_adapter,
        "pokemon": [
            {
                "species": mon["species"],
                "is_shiny": mon["shiny"],
                "location": location,
                "record_format": mon["record_format"],
                "record_data": mon["record"],
                **({"level": mon["level"], "nickname": mon["nickname"]}
                   if "level" in mon else {}),
            }
            for mon, location in records
        ],
    }


def main():
    if len(sys.argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    args = sys.argv[1:]
    json_path = None
    if "--json" in args:
        index = args.index("--json")
        if index + 1 >= len(args):
            raise ValueError("--json requires an output file path.")
        json_path = pathlib.Path(args[index + 1])
        del args[index:index + 2]
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    path = pathlib.Path(args[0])
    adapter = args[1] if len(args) > 1 else None
    paths = sorted(path.glob("*")) if path.is_dir() else [path]
    paths = [p for p in paths if p.is_file() and (
        not path.is_dir() or (p.suffix.lower() in {".sav", ".dsv"} or p.name.lower() == "main"))]
    if not paths:
        raise ValueError("No .sav or .dsv files found in that folder.")
    failed = False
    saves = []
    for file_path in paths:
        try:
            if path.is_dir() and adapter is None and file_path.stat().st_size not in {SAVE_SIZE, ORAS_SAVE_SIZE, SWSH_SAVE_SIZE}:
                print(f"Skipping: {file_path} (not a supported DS, ORAS, or Sword/Shield save)")
                continue
            saves.append(scan(file_path, adapter))
        except Exception as error:
            failed = True
            print(f"{file_path}: {error}", file=sys.stderr)
    if json_path is not None:
        json_path.write_text(
            json.dumps({"saves": saves}, indent=2) + chr(10),
            encoding="utf-8",
        )
        print(f"JSON inventory: {json_path.resolve()}")
    return 1 if failed else 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(error, file=sys.stderr)
        raise SystemExit(1)
