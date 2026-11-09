extends RefCounted

const NoteRibbon := preload("res://scripts/ui/note_ribbon.gd")


static func run(check: Callable) -> void:
	check.call(NoteRibbon.build([]).is_empty(), "an empty word has no ribbon geometry")
	var cases := {
		"touching level": [Rect2(0, 20, 80, 52), Rect2(80, 20, 80, 52)],
		"gapped level": [Rect2(0, 20, 80, 52), Rect2(140, 20, 80, 52)],
		"touching upward jump": [Rect2(0, 150, 80, 52), Rect2(80, 0, 80, 52)],
		"touching downward jump": [Rect2(0, 0, 80, 52), Rect2(80, 150, 80, 52)],
		"gapped jump": [Rect2(0, 180, 80, 52), Rect2(240, 0, 80, 52)],
		"long nodes with gapped jump": [Rect2(0, 180, 120, 52), Rect2(220, 0, 120, 52)],
		"alternating steps": [Rect2(0, 0, 60, 52), Rect2(60, 160, 60, 52),
			Rect2(120, 0, 60, 52), Rect2(220, 160, 60, 52)],
		"tiny notes": [Rect2(0, 200, 4, 52), Rect2(4, 0, 4, 52), Rect2(8, 200, 4, 52)],
		"shared center x": [Rect2(0, 0, 40, 52), Rect2(0, 150, 40, 52)],
		"reversed order": [Rect2(140, 0, 80, 52), Rect2(0, 180, 80, 52)],
	}
	for label in cases:
		var rects: Array[Rect2] = []
		rects.assign(cases[label])
		var original := rects.duplicate()
		var body: PackedVector2Array = NoteRibbon.build(rects)
		check.call(body.size() >= 3 and _area(body) > 0.0
				and not Geometry2D.is_polygon_clockwise(body),
				"%s has a positive-area outer silhouette with consistent screen winding" % label)
		var triangles := Geometry2D.triangulate_polygon(body)
		check.call(triangles.size() >= 3, "%s produces a drawable, non-self-intersecting body" % label)
		for i in rects.size():
			var rect := rects[i]
			check.call(Geometry2D.is_point_in_polygon(rect.get_center(), body),
					"%s preserves note %d's actual center" % [label, i])
			var note_body := NoteRibbon.rounded_rect(rect)
			var retained := true
			for vertex in note_body:
				retained = retained and Geometry2D.is_point_in_polygon(vertex.lerp(rect.get_center(), 0.001), body)
			check.call(retained, "%s preserves note %d's rounded rectangle" % [label, i])
			if i == 0:
				continue
			var previous := rects[i - 1]
			var anchors: PackedVector2Array = NoteRibbon.bridge_anchors(previous, rect)
			check.call(anchors.size() == 2 and is_equal_approx(anchors[0].y, previous.get_center().y)
					and is_equal_approx(anchors[1].y, rect.get_center().y),
					"%s anchors its join at the actual note center heights" % label)
			if previous.end.x <= rect.position.x:
				check.call(anchors[0].x >= previous.get_center().x - 0.001
						and anchors[0].x < previous.end.x
						and anchors[1].x > rect.position.x
						and anchors[1].x <= rect.get_center().x + 0.001
						and (previous.size.x <= previous.size.y or anchors[0].x > previous.get_center().x)
						and (rect.size.x <= rect.size.y or anchors[1].x < rect.get_center().x)
						and anchors[1].x > anchors[0].x,
						"%s joins only the facing end caps with a positive-width overlap" % label)
			elif previous.position.x >= rect.end.x:
				check.call(anchors[0].x > previous.position.x
						and anchors[0].x <= previous.get_center().x + 0.001
						and anchors[1].x < rect.end.x
						and anchors[1].x >= rect.get_center().x - 0.001
						and (previous.size.x <= previous.size.y or anchors[0].x < previous.get_center().x)
						and (rect.size.x <= rect.size.y or anchors[1].x > rect.get_center().x)
						and anchors[1].x < anchors[0].x,
						"%s traverses the corresponding facing caps in the opposite direction" % label)
			var midpoint := anchors[0].lerp(anchors[1], 0.5)
			var half_height := (previous.size.y + rect.size.y) * 0.25
			check.call(Geometry2D.is_point_in_polygon(midpoint, body)
					and Geometry2D.is_point_in_polygon(midpoint + Vector2(0, half_height * 0.9), body)
					and Geometry2D.is_point_in_polygon(midpoint - Vector2(0, half_height * 0.9), body),
					"%s uses a solid full-height bridge, including between touching note times" % label)
		check.call(rects == original, "%s never changes the caller's note rectangles" % label)
	_test_short_join(check)
	var r := Rect2(10, 20, 4, 52)
	var clip: PackedVector2Array = NoteRibbon.rect_polygon(r)
	check.call(clip.size() == 4 and is_equal_approx(_area(clip), 208.0),
			"a four-corner clip polygon retains the full rectangle dimensions")
	var rounded: PackedVector2Array = NoteRibbon.rounded_rect(r)
	check.call(rounded.size() > 4 and Geometry2D.triangulate_polygon(rounded).size() > 0
			and Geometry2D.is_point_in_polygon(r.get_center(), rounded),
			"a tiny standalone note still has a valid rounded body")
	var valid: Array[Rect2] = [Rect2(0, 0, 0, 52), Rect2(10, 20, 40, 52)]
	check.call(Geometry2D.is_point_in_polygon(valid[1].get_center(), NoteRibbon.build(valid)),
			"zero-area input rectangles cannot invalidate the remaining word geometry")


static func _test_short_join(check: Callable) -> void:
	# A center-to-center connector used to start the diagonal halfway through
	# each long syllable, filling empty space outside the node before its end.
	var left := Rect2(0, 180, 120, 52)
	var right := Rect2(220, 0, 120, 52)
	var rects: Array[Rect2] = [left, right]
	var body: PackedVector2Array = NoteRibbon.build(rects)
	var old_a := left.get_center()
	var old_b := right.get_center()
	var anchors: PackedVector2Array = NoteRibbon.bridge_anchors(left, right)
	var before_end := old_a.lerp(old_b, (anchors[0].x - 2.0 - old_a.x) / (old_b.x - old_a.x))
	var after_begin := old_a.lerp(old_b, (anchors[1].x + 2.0 - old_a.x) / (old_b.x - old_a.x))
	check.call(before_end.x < left.end.x and before_end.y < left.position.y
			and not Geometry2D.is_point_in_polygon(before_end, body),
			"the diagonal no longer fills empty space before the first syllable's end")
	check.call(after_begin.x > right.position.x and after_begin.y > right.end.y
			and not Geometry2D.is_point_in_polygon(after_begin, body),
			"the diagonal stops filling empty space after the next syllable's beginning")
	var before_label := Vector2(left.get_center().x + left.size.x * 0.1, left.position.y - 2.0)
	var after_label := Vector2(right.get_center().x - right.size.x * 0.1, right.end.y + 2.0)
	check.call(not Geometry2D.is_point_in_polygon(before_label, body)
			and not Geometry2D.is_point_in_polygon(after_label, body),
			"the labeled center spans stay flat instead of sprouting the diagonal join")
	check.call(anchors[0].x > left.get_center().x and anchors[1].x < right.get_center().x
			and Geometry2D.is_point_in_polygon(anchors[0].lerp(anchors[1], 0.5), body),
			"the shorter endpoint join still fills the temporal gap between syllables")


static func _area(points: PackedVector2Array) -> float:
	var sum := 0.0
	for i in points.size():
		sum += points[i].cross(points[(i + 1) % points.size()])
	return sum * 0.5
