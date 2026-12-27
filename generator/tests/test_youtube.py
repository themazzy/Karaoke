import subprocess

import pytest

from karaoke_gen import youtube


@pytest.fixture(autouse=True)
def clean_youtube_auth(monkeypatch):
    monkeypatch.delenv("KARAOKE_YOUTUBE_COOKIES", raising=False)
    monkeypatch.delenv("KARAOKE_YOUTUBE_BROWSER", raising=False)
    monkeypatch.delenv("KARAOKE_YTDLP", raising=False)
    monkeypatch.setattr(youtube, "_ytdlp_cmd", lambda: ["yt-dlp"])


def result(code=0, stdout="", stderr=""):
    return subprocess.CompletedProcess(["yt-dlp"], code, stdout, stderr)


def test_node_only_installation_enables_node_for_youtube(monkeypatch):
    monkeypatch.setattr(youtube.shutil, "which",
                        lambda name: "C:/Tools/node.exe" if name == "node" else None)
    args = youtube._base_args()
    assert args[args.index("--js-runtimes") + 1] == "node:C:/Tools/node.exe"


def test_deno_is_preferred_when_both_runtimes_exist(monkeypatch):
    monkeypatch.setattr(youtube.shutil, "which", lambda name: f"/tools/{name}")
    args = youtube._base_args()
    assert args[args.index("--js-runtimes") + 1] == "deno:/tools/deno"


def test_cookies_are_explicit_and_used_for_search_and_download(tmp_path, monkeypatch):
    cookie_file = tmp_path / "private sign-in.txt"
    contents = "# Netscape HTTP Cookie File\n"
    cookie_file.write_text(contents, encoding="utf-8")
    monkeypatch.setenv("KARAOKE_YOUTUBE_COOKIES", str(cookie_file))
    commands = []

    def fake_run(cmd):
        commands.append(cmd)
        if "--print" in cmd:
            return result(stdout="abcdefghijk\n")
        if "--skip-download" not in cmd:
            (tmp_path / "source.info.json").write_text('{"subtitles": {}}', encoding="utf-8")
            (tmp_path / "source.mkv").touch()
        return result()

    monkeypatch.setattr(youtube, "_run", fake_run)
    assert youtube.search_url("a song") == "https://www.youtube.com/watch?v=abcdefghijk"
    youtube.download("https://youtu.be/abcdefghijk", tmp_path)
    assert len(commands) == 3
    assert all(cmd[cmd.index("--cookies") + 1] == str(cookie_file) for cmd in commands)
    assert cookie_file.read_text(encoding="utf-8") == contents


def test_blank_auth_never_reads_browser_cookies():
    args = youtube._base_args()
    assert "--cookies" not in args and "--cookies-from-browser" not in args


def test_missing_cookie_file_has_actionable_error(tmp_path, monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_COOKIES", str(tmp_path / "missing.txt"))
    with pytest.raises(youtube.YouTubeError, match="cookies file not found"):
        youtube.search_url("a song")


def test_search_bot_check_is_not_reported_as_no_results(monkeypatch):
    monkeypatch.setattr(youtube, "_run", lambda cmd: result(
        1, stderr="ERROR: Sign in to confirm you’re not a bot."))
    with pytest.raises(youtube.AuthenticationRequired, match="Settings.*Sign in with browser"):
        youtube.search_url("a song")


def test_download_bot_check_explains_authentication(tmp_path, monkeypatch):
    monkeypatch.setattr(youtube, "_run", lambda cmd: result(
        1, stderr="ERROR: Sign in to confirm you're not a bot."))
    with pytest.raises(youtube.AuthenticationRequired, match="requires sign-in"):
        youtube.download("https://youtu.be/abcdefghijk", tmp_path)


def test_rejected_cookies_explain_how_to_refresh(monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_COOKIES", "private.txt")
    with pytest.raises(youtube.AuthenticationRequired, match="rejected the saved sign-in"):
        youtube._raise_failure(result(1, stderr="The cookies are no longer valid"), "download")


def test_search_network_errors_are_not_reported_as_no_results(monkeypatch):
    monkeypatch.setattr(youtube, "_run", lambda cmd: result(1, stderr="Connection timed out"))
    with pytest.raises(youtube.YouTubeError, match="Connection timed out"):
        youtube.search_url("a song")


def test_rate_limit_explains_waiting():
    with pytest.raises(youtube.YouTubeError, match="Wait before retrying"):
        youtube._raise_failure(result(1, stderr="HTTP Error 429: Too Many Requests"), "download")


def test_empty_successful_search_is_still_an_empty_result(monkeypatch):
    monkeypatch.setattr(youtube, "_run", lambda cmd: result())
    assert youtube.search_url("a song") is None


def test_chosen_browser_signs_in(monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_BROWSER", "firefox")
    args = youtube._base_args()
    assert args[args.index("--cookies-from-browser") + 1] == "firefox"


def test_cookie_file_wins_over_browser(tmp_path, monkeypatch):
    cookie_file = tmp_path / "cookies.txt"
    cookie_file.write_text("# Netscape HTTP Cookie File\n", encoding="utf-8")
    monkeypatch.setenv("KARAOKE_YOUTUBE_COOKIES", str(cookie_file))
    monkeypatch.setenv("KARAOKE_YOUTUBE_BROWSER", "firefox")
    args = youtube._base_args()
    assert "--cookies" in args and "--cookies-from-browser" not in args


def test_unknown_browser_is_refused(monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_BROWSER", "netscape")
    with pytest.raises(youtube.YouTubeError, match="unknown browser"):
        youtube._base_args()


def test_locked_browser_cookies_suggest_firefox(monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_BROWSER", "chrome")
    with pytest.raises(youtube.AuthenticationRequired, match="Firefox"):
        youtube._raise_failure(result(1, stderr="ERROR: Could not copy Chrome cookie database"),
                               "download")


def test_bot_check_without_sign_in_points_to_browser_option():
    with pytest.raises(youtube.AuthenticationRequired, match="Sign in with browser"):
        youtube._raise_failure(result(1, stderr="Sign in to confirm you're not a bot"),
                               "download")


def test_bundled_ytdlp_is_used_and_updated_once_a_day(tmp_path, monkeypatch):
    exe = tmp_path / "yt-dlp.exe"
    exe.write_bytes(b"")
    monkeypatch.setenv("KARAOKE_YTDLP", str(exe))
    calls = []
    monkeypatch.setattr(youtube.subprocess, "run",
                        lambda cmd, **k: calls.append(cmd) or result(0, "Updated"))
    monkeypatch.setattr(youtube, "_updated", False)
    assert youtube._standalone() == exe
    youtube._keep_current(exe)
    youtube._keep_current(exe)  # once per process
    assert calls == [[str(exe), "-U"]]
    monkeypatch.setattr(youtube, "_updated", False)
    youtube._keep_current(exe)  # updated less than a day ago
    assert len(calls) == 1


def test_audio_only_download_asks_for_one_audio_stream(tmp_path, monkeypatch):
    calls = []

    def fake_run(cmd):
        calls.append(cmd)
        if "--skip-download" not in cmd:
            (tmp_path / "source.info.json").write_text("{}", encoding="utf-8")
            (tmp_path / "source.m4a").write_bytes(b"")
            (tmp_path / "source.jpg").write_bytes(b"")
        return result(0)

    monkeypatch.setattr(youtube, "_run", fake_run)
    dl = youtube.download("https://youtu.be/x", tmp_path, audio_only=True)
    assert calls[0][calls[0].index("-f") + 1] == youtube.AUDIO_FORMAT
    assert "--merge-output-format" not in calls[0]
    assert dl.media.name == "source.m4a" and dl.thumbnail == tmp_path / "source.jpg"


def test_bot_check_retries_other_player_clients(tmp_path, monkeypatch):
    calls = []

    def fake_run(cmd):
        calls.append(cmd)
        if "--skip-download" in cmd:
            return result(0)
        if "youtube:player_client=tv_simply" in cmd:
            (tmp_path / "source.info.json").write_text("{}", encoding="utf-8")
            (tmp_path / "source.m4a").write_bytes(b"")
            return result(0)
        return result(1, stderr="ERROR: Sign in to confirm you're not a bot.")

    monkeypatch.setattr(youtube, "_run", fake_run)
    dl = youtube.download("https://youtu.be/abcdefghijk", tmp_path, audio_only=True)
    assert dl.media.name == "source.m4a"
    clients = [c[c.index("--extractor-args") + 1] for c in calls if "--extractor-args" in c]
    assert clients == ["youtube:player_client=android_vr", "youtube:player_client=tv_simply"]
    assert all(c[-1] == "https://youtu.be/abcdefghijk" for c in calls)


def test_no_client_retries_with_a_sign_in(tmp_path, monkeypatch):
    monkeypatch.setenv("KARAOKE_YOUTUBE_BROWSER", "firefox")
    calls = []
    monkeypatch.setattr(youtube, "_run", lambda cmd: calls.append(cmd) or result(
        1, stderr="ERROR: Sign in to confirm you're not a bot."))
    with pytest.raises(youtube.AuthenticationRequired):
        youtube.download("https://youtu.be/abcdefghijk", tmp_path, audio_only=True)
    assert len(calls) == 1
