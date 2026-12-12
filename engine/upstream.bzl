"""Pinned upstream source archives for io.gizlet.runtime-love (SHA-256 verified)."""

load("@gizlet_os//third_party:pinned_files.bzl", "pinned_files_extension")

LOVE_VERSION = "11.5"
LOVE_ARCHIVE = "love-11.5-linux-src.tar.gz"
LOVE_URL = "https://github.com/love2d/love/releases/download/11.5/" + LOVE_ARCHIVE
LOVE_SHA256 = "066e0843f71aa9fd28b8eaf27d41abb74bfaef7556153ac2e3cf08eafc874c39"

THEORA_VERSION = "1.2.0+dfsg"
THEORA_ARCHIVE = "libtheora_1.2.0+dfsg.orig.tar.gz"
THEORA_URL = "https://snapshot.debian.org/archive/debian/20261208T000000Z/pool/main/libt/libtheora/" + THEORA_ARCHIVE
THEORA_SHA256 = "92a32e9c1d79984e6fc6abe325da05bf4ec97ee38d1a4d49d338545ed050a28f"

SDL2_VERSION = "2.32.10"
SDL2_ARCHIVE = "SDL2-2.32.10.tar.gz"
SDL2_URL = "https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/" + SDL2_ARCHIVE
SDL2_SHA256 = "5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165"

upstream = pinned_files_extension(
    name = "upstream",
    files = {
        LOVE_ARCHIVE: [LOVE_URL, LOVE_SHA256],
        THEORA_ARCHIVE: [THEORA_URL, THEORA_SHA256],
        SDL2_ARCHIVE: [SDL2_URL, SDL2_SHA256],
    },
    doc = "Provides SHA-256 pinned LÖVE 11.5, libtheora 1.2.0+dfsg, and SDL2 2.32.10 source archives.",
)
