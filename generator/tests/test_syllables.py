import pytest

from karaoke_gen.syllables import split_czech, split_line, split_word


@pytest.mark.parametrize("word,expected", [
    ("pohoda", ["po", "ho", "da"]),
    ("Hvězdo", ["Hvě", "zdo"]),
    ("mouka", ["mou", "ka"]),
    ("vlk", ["vlk"]),
    ("krk", ["krk"]),
    ("Ahoj", ["A", "hoj"]),
    ("srdce", ["srd", "ce"]),
    ("auto", ["au", "to"]),
])
def test_czech(word, expected):
    assert split_czech(word) == expected


def test_english_uses_pyphen():
    assert split_word("hello", "en") == ["hel", "lo"]


def test_unknown_language_keeps_word():
    assert split_word("hello", "xx") == ["hello"]


def test_split_line_spaces_and_punctuation():
    words = split_line("Ahoj, světe!", "cs")
    assert words == [["A", "hoj, "], ["svě", "te!"]]
    assert "".join(s for w in words for s in w) == "Ahoj, světe!"


def test_split_line_lone_punctuation_attaches():
    words = split_line("la - la", "en")
    assert "".join(s for w in words for s in w) == "la - la"
