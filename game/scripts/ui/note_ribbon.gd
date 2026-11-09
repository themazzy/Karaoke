extends RefCounted
## Pure word-body geometry. The highway caches this at its current size and
## translates it while scrolling; building it never changes musical timing.

const CORNER_STEPS := 6


static func build(rects: Array[Rect2]) -> PackedVector2Array:
	var body := PackedVector2Array()
	var previous := Rect2()
	var have_previous := false
	for source in rects:
		var current := source.abs()
		if not current.has_area():
			continue
		if have_previous:
			# Join only the facing end caps, keeping the flat syllable bodies
			# intact. A small overlap prevents a zero-width joint at touching times.
			body = _merge_outer(body, _bridge(previous, current))
		body = _merge_outer(body, rounded_rect(current))
		previous = current
		have_previous = true
	return body


static func rounded_rect(rect: Rect2) -> PackedVector2Array:
	var r := rect.abs()
	var points := PackedVector2Array()
	if not r.has_area():
		return points
	var radius := minf(r.size.x, r.size.y) * 0.5
	var centers := [Vector2(r.end.x - radius, r.position.y + radius),
		Vector2(r.end.x - radius, r.end.y - radius),
		Vector2(r.position.x + radius, r.end.y - radius),
		Vector2(r.position.x + radius, r.position.y + radius)]
	for corner in 4:
		for step in CORNER_STEPS + 1:
			var angle := -PI * 0.5 + corner * PI * 0.5 + float(step) / CORNER_STEPS * PI * 0.5
			var point: Vector2 = centers[corner] + Vector2(cos(angle), sin(angle)) * radius
			# Capsules have coincident corner centers: avoid duplicate vertices
			# where their quarter circles meet, including on four-pixel notes.
			if points.is_empty() or points[-1].distance_squared_to(point) > 1e-8:
				points.append(point)
	if points.size() > 1 and points[0].distance_squared_to(points[-1]) <= 1e-8:
		points.remove_at(points.size() - 1)
	return points


static func rect_polygon(rect: Rect2) -> PackedVector2Array:
	var r := rect.abs()
	if not r.has_area():
		return PackedVector2Array()
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y),
		r.end, Vector2(r.position.x, r.end.y)])


static func bridge_anchors(left: Rect2, right: Rect2) -> PackedVector2Array:
	var a := left.get_center()
	var b := right.get_center()
	var direction := 1.0 if b.x >= a.x else -1.0
	var left_cap := minf(left.size.y, left.size.x) * 0.5
	var right_cap := minf(right.size.y, right.size.x) * 0.5
	a.x = left.end.x - left_cap if direction > 0.0 else left.position.x + left_cap
	b.x = right.position.x + right_cap if direction > 0.0 else right.end.x - right_cap
	# Overlapping rectangles may have no distinct facing ends. Keep the
	# existing safe bridge for that degenerate case and shared-center inputs.
	if direction * (b.x - a.x) <= 0.0:
		a = left.get_center()
		b = right.get_center()
	return PackedVector2Array([a, b])


static func _bridge(left: Rect2, right: Rect2) -> PackedVector2Array:
	var anchors := bridge_anchors(left, right)
	var a := anchors[0]
	var b := anchors[1]
	if is_equal_approx(a.x, b.x):
		# Overlapping notes can share a center x. Give a vertical connector
		# real width too, rather than handing the union a degenerate polygon.
		var width := minf(left.size.x, right.size.x)
		var top := minf(left.position.y, right.position.y)
		var bottom := maxf(left.end.y, right.end.y)
		return rect_polygon(Rect2(a.x - width * 0.5, top, width, bottom - top))
	var points := PackedVector2Array([
		Vector2(a.x, left.position.y), Vector2(b.x, right.position.y),
		Vector2(b.x, right.end.y), Vector2(a.x, left.end.y)])
	if Geometry2D.is_polygon_clockwise(points):
		points.reverse()
	return points


static func _merge_outer(a: PackedVector2Array, b: PackedVector2Array) -> PackedVector2Array:
	if a.is_empty():
		return b
	if b.is_empty():
		return a
	var largest := PackedVector2Array()
	var largest_area := 0.0
	for polygon in Geometry2D.merge_polygons(a, b):
		var area := 0.0
		for i in polygon.size():
			area += polygon[i].cross(polygon[(i + 1) % polygon.size()])
		area = absf(area)
		if area > largest_area:
			largest_area = area
			largest = polygon
	# Holes are deliberately filled: one outer boundary is the drawable body.
	# Consistent winding is screen-clockwise (Cartesian counter-clockwise).
	if Geometry2D.is_polygon_clockwise(largest):
		largest.reverse()
	return largest
