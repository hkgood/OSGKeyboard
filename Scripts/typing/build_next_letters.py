"""Build sorted, fixed-width next-key records for memory-mapped lookup."""
import re
from collections import Counter, defaultdict
from functools import lru_cache
from pathlib import Path
from string import ascii_lowercase

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "OSGKeyboardShared/Resources/Typing"
OUTPUT = RESOURCES / "next_letters.bin"
KEYS = ascii_lowercase + ";"


def english():
    for line in (RESOURCES / "English/english_lexicon.tsv").read_text().splitlines():
        word, rank = line.split()
        yield word, 10 ** (int(rank) / 100)


def pinyin():
    path = ROOT / "OSGKeyboard/Resources/Typing/Rime/osg_pinyin.dict.yaml"
    with path.open() as source:
        for line in source:
            if line.strip() == "...":
                break
        for line in source:
            _, code, weight = line.rstrip().split("\t")
            yield code, int(weight)


def encode(tag, prefix, bucket):
    total = sum(bucket.values())
    # Square root preserves small probabilities at byte precision.
    scores = bytes(round(255 * (bucket[c] / total) ** .5) for c in KEYS)
    return (tag + prefix).encode().ljust(9, b"\0") + scores


def records(tag, words, minimum):
    counts = defaultdict(Counter)
    for word, weight in words:
        if not word.isascii() or not word.isalpha():
            continue
        for size in range(1, min(8, len(word)) + 1):
            # The empty continuation competes with letters in the denominator.
            counts[word[:size]][word[size:size + 1]] += weight
    for prefix, bucket in sorted(counts.items()):
        if sum(bucket.values()) >= minimum and any(bucket):
            yield encode(tag, prefix, bucket)


def double_encoder(schema):
    # Reuse the actual ordered speller transforms rather than a second key map.
    source = (ROOT / "OSGKeyboardShared/Typing/RimeSchemaGenerator.swift").read_text()
    block = source.split("private static func algebraRules", 1)[1].split("case ." + schema, 1)[1]
    rules = re.findall(r'"([^"]+)"', block.split("return [", 1)[1].split("\n            ]", 1)[0])
    assert rules[-1].startswith("xlit/")

    @lru_cache(None)
    def codes(syllable):
        if syllable in {"hm", "m", "n", "ng"}:
            return ()
        variants = {syllable}
        for rule in rules:
            operation, pattern, *rest = rule.split("/")
            if operation == "erase":
                variants = {s for s in variants if not re.search(pattern, s)}
            elif operation == "xlit":
                mapping = str.maketrans(pattern, rest[0])
                variants = {s.translate(mapping) for s in variants}
            else:
                assert operation in {"derive", "xform"}
                replacement = rest[0].replace("$", chr(92))
                changed = {re.sub(pattern, replacement, s) for s in variants}
                variants = variants | changed if operation == "derive" else changed
        return sorted(s for s in variants if len(s) == 2 and all(c in KEYS for c in s))

    return codes


def double_records(tag, schema):
    codes = double_encoder(schema)
    assert "zh" in codes("zang") and "vs" in codes("zhong")
    assert ("jk" if tag == "x" else "j;") in codes("jing")
    counts = defaultdict(Counter)
    initials = Counter()
    for spelling, weight in pinyin():
        previous = ()
        for syllable in spelling.split():
            current = codes(syllable)
            for pair in current:
                share = weight / len(current)
                initials[pair[0]] += share
                counts[pair[0]][pair[1]] += share
                counts[pair]  # Keep valid syllables even without observed followers.
                for prior in previous:
                    counts[prior][pair[0]] += share / len(previous)
                    counts[prior + pair[0]][pair[1]] += share / len(previous)
            previous = current
    for prefix, bucket in sorted(counts.items()):
        if len(prefix) == 3 and sum(bucket.values()) < 1000:
            continue  # Back off to the current initial at runtime.
        if len(prefix) == 2 and sum(bucket.values()) < 1000:
            bucket = initials
        yield encode(tag, prefix, bucket)


if __name__ == "__main__":
    with OUTPUT.open("wb") as output:
        output.write(b"NXT2")
        output.writelines(records("e", english(), 1_000_000))
        output.writelines(double_records("m", "microsoftDoublePinyin"))
        output.writelines(records("p", ((s.replace(" ", ""), w) for s, w in pinyin()), 1000))
        output.writelines(double_records("x", "xiaoheDoublePinyin"))
