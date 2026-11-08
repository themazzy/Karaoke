class_name Scores
extends RefCounted
## Best score per song folder, kept in user://scores.cfg.

## Where scores are kept (the tests use their own file).
static var path := "user://scores.cfg"


static func best(song_dir: String) -> int:
	var cfg := ConfigFile.new()
	cfg.load(path)
	return int(cfg.get_value("best", _key(song_dir), -1))


static func record(song_dir: String, score: int) -> bool:
	## Stores the score if it beats the old best. True for a new best.
	var cfg := ConfigFile.new()
	cfg.load(path)
	var key := _key(song_dir)
	if score <= int(cfg.get_value("best", key, -1)):
		return false
	cfg.set_value("best", key, score)
	cfg.save(path)
	return true


static func _key(song_dir: String) -> String:
	# Folder name, so a moved library keeps its scores. ConfigFile keys must not
	# contain "=" or quotes; the md5 sidesteps every odd character in titles.
	return song_dir.simplify_path().get_file().md5_text()
