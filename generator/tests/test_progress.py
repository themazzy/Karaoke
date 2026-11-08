import io
import json

from karaoke_gen.progress import Progress


def test_json_progress_preserves_unicode_on_legacy_windows_stdout():
    output = io.BytesIO()
    stream = io.TextIOWrapper(output, encoding="cp1252")
    progress = Progress(json_mode=True, stream=stream)
    message = "YouTube sign-in → Nastavení 東京"
    progress.error(message)
    progress.done("Songs/Žluťoučký/東京")
    events = [json.loads(line) for line in output.getvalue().decode("ascii").splitlines()]
    assert events[0]["message"] == message
    assert events[1]["song_dir"] == "Songs/Žluťoučký/東京"
