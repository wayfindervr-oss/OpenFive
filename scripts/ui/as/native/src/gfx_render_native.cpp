// See gfx_render_native.h. Every function mirrors the gfx_renderer.gd function of the same name; comments there.
// Arithmetic rule (bit-exact with the GDScript reference): Vector2 / Rect2 / Transform2D / Color operations go
// through the engine's own types (float32, the same inline code as the engine); a GDScript `float` expression on
// their components is evaluated here in double, one operation per statement (no contraction), and rounded to float
// where GDScript stores it back into a Vector2 / Color.
#include "gfx_render_native.h"

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/texture2d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <cmath>
#include <cstdio>
#include <string>

using namespace godot;

namespace {

struct Names {
	StringName visible, removed, is_mask_of, matrix, cxform, mul, add, blend_mode, mask_clip, clip_depth, depth, children,
			graphics, draws, scale9, custom_draw, def, level_root, parent, kind, ratio, draws_end, glyphs, rect, verts, uvs,
			color, snap, repeat, texture, resolved, em, script, world_matrix, resolve_draw_texture, _draw_text, _material,
			_add_material, _mk_cx, get_rid;
	String morph, shape;
	Names() {
#define N(x) x = StringName(#x)
		N(visible); N(removed); N(is_mask_of); N(matrix); N(cxform); N(mul); N(add); N(blend_mode); N(mask_clip);
		N(clip_depth); N(depth); N(children); N(graphics); N(draws); N(scale9); N(custom_draw); N(def); N(level_root);
		N(parent); N(kind); N(ratio); N(draws_end); N(glyphs); N(rect); N(verts); N(uvs); N(color); N(snap); N(repeat);
		N(texture); N(resolved); N(em); N(script); N(world_matrix); N(resolve_draw_texture); N(_draw_text); N(_material);
		N(_add_material); N(_mk_cx); N(get_rid);
#undef N
		morph = "morph";
		shape = "shape";
	}
};
Names *S = nullptr;

enum { K_NONE = 0, K_SPRITE = 1, K_SHAPE = 2, K_TEXT = 3 };

inline Variant fld(const Variant &o, const StringName &n) {
	bool ok = false;
	return o.get_named(n, ok);
}
inline bool is_null(const Variant &v) {
	if (v.get_type() == Variant::NIL) return true;
	if (v.get_type() == Variant::OBJECT) {
		ObjectID id = v;
		return (uint64_t)id == 0;
	}
	return false;
}
inline uint64_t oid(const Variant &v) {
	if (v.get_type() != Variant::OBJECT) return 0;
	ObjectID id = v;
	return (uint64_t)id;
}
inline bool is_identity(const GfxRenderNative::Cx &c) {
	return c.mul == Color(1, 1, 1, 1) && c.add == Color(0, 0, 0, 0);
}
inline GfxRenderNative::Cx read_cx(const Variant &cxo) {
	GfxRenderNative::Cx c;
	c.mul = fld(cxo, S->mul);
	c.add = fld(cxo, S->add);
	return c;
}
// GfxCxform.concat (products and sums in double, stored as float)
inline GfxRenderNative::Cx concat(const GfxRenderNative::Cx &p, const GfxRenderNative::Cx &c) {
	GfxRenderNative::Cx r;
	for (int i = 0; i < 4; i++) {
		double m = (double)p.mul[i];
		double mm = m * (double)c.mul[i];
		r.mul[i] = (float)mm;
		double a = m * (double)c.add[i];
		a = a + (double)p.add[i];
		r.add[i] = (float)a;
	}
	return r;
}
inline double clamp01(double v) { return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v); }
// GfxCxform.apply
inline Color apply(const GfxRenderNative::Cx &cx, const Color &col) {
	Color o;
	for (int i = 0; i < 4; i++) {
		double v = (double)col[i] * (double)cx.mul[i];
		v = v + (double)cx.add[i];
		o[i] = (float)clamp01(v);
	}
	return o;
}
inline PackedVector2Array xform_arr(const Transform2D &m, const PackedVector2Array &v) {
	PackedVector2Array out;
	int64_t n = v.size();
	out.resize(n);
	const Vector2 *r = v.ptr();
	Vector2 *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) w[i] = m.xform(r[i]);
	return out;
}
inline double absd(double v) { return v < 0.0 ? -v : v; }
inline double maxd(double a, double b) { return a > b ? a : b; }
inline double mind(double a, double b) { return a < b ? a : b; }
// GDScript roundf / ceilf / floorf (Math::round = ::round, half away from zero)
inline double edge_dist(int e, const Vector2 &p, const Rect2 &r) {
	switch (e) {
		case 0: return (double)p.x - (double)r.position.x;
		case 1: return (double)r.get_end().x - (double)p.x;
		case 2: return (double)p.y - (double)r.position.y;
		default: return (double)r.get_end().y - (double)p.y;
	}
}
inline Rect2 tri_box(const Vector2 &a, const Vector2 &b, const Vector2 &c) {
	return Rect2(a, Vector2()).expand(b).expand(c);
}

}  // namespace

GfxRenderNative::GfxRenderNative() {
	if (S == nullptr) S = new Names();
}

GfxRenderNative::~GfxRenderNative() {
	// (no RenderingServer calls here: an object freed at exit may outlive the server. The items go with free_items,
	// called by GfxPlayer on leaving the tree, as the GDScript renderer's)
}

void GfxRenderNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "cfg"), &GfxRenderNative::setup);
	ClassDB::bind_method(D_METHOD("bind_owner", "gd"), &GfxRenderNative::bind_owner);
	ClassDB::bind_method(D_METHOD("begin", "parent", "pixel_xform", "flags"), &GfxRenderNative::begin);
	ClassDB::bind_method(D_METHOD("draw_levels", "player", "roots", "base"), &GfxRenderNative::draw_levels);
	ClassDB::bind_method(D_METHOD("end"), &GfxRenderNative::end);
	ClassDB::bind_method(D_METHOD("free_items"), &GfxRenderNative::free_items);
	ClassDB::bind_method(D_METHOD("emit", "verts", "col", "tex", "uvs", "add", "repeat"), &GfxRenderNative::emit);
	ClassDB::bind_method(D_METHOD("emit_vertex_colored", "verts", "cols"), &GfxRenderNative::emit_vertex_colored);
	ClassDB::bind_method(D_METHOD("emit_map_runs", "runs", "xform", "wv", "alpha", "cull"), &GfxRenderNative::emit_map_runs);
	ClassDB::bind_method(D_METHOD("flush"), &GfxRenderNative::flush);
	ClassDB::bind_method(D_METHOD("begin_group", "alpha"), &GfxRenderNative::begin_group);
	ClassDB::bind_method(D_METHOD("end_group"), &GfxRenderNative::end_group);
	ClassDB::bind_method(D_METHOD("get_stats"), &GfxRenderNative::get_stats);
	ClassDB::bind_method(D_METHOD("item_count"), &GfxRenderNative::item_count);
	ClassDB::bind_method(D_METHOD("retain_slot"), &GfxRenderNative::retain_slot);
	ClassDB::bind_method(D_METHOD("set_record", "on"), &GfxRenderNative::set_record);
	ClassDB::bind_method(D_METHOD("take_record"), &GfxRenderNative::take_record);
}

void GfxRenderNative::setup(const Dictionary &cfg) {
	sid_sprite = oid(cfg.get("GfxSprite", Variant()));
	sid_shape = oid(cfg.get("GfxShapeInst", Variant()));
	sid_text = oid(cfg.get("GfxTextField", Variant()));
}

void GfxRenderNative::bind_owner(Object *p_gd) { gd = p_gd; }

Dictionary GfxRenderNative::get_stats() const {
	Dictionary d;
	d["draws"] = st_draws;
	d["tris"] = st_tris;
	d["items"] = (int64_t)items.size();
	d["map_culled"] = map_culled;
	return d;
}

void GfxRenderNative::free_items() {
	RenderingServer *rs = RenderingServer::get_singleton();
	if (rs != nullptr) {
		for (const RID &r : items) rs->free_rid(r);
	}
	items.clear();
}

RID GfxRenderNative::new_item(const RID &parent) {
	RenderingServer *rs = RenderingServer::get_singleton();
	RID it = rs->canvas_item_create();
	rs->canvas_item_set_parent(it, parent);
	rs->canvas_item_set_draw_index(it, draw_index);
	draw_index += 1;
	if (recording) {
		int64_t pi = -1;
		auto f = rec_index.find(parent.get_id());
		if (f != rec_index.end()) pi = f->second;
		rec_index[it.get_id()] = (int64_t)items.size();
		Array e;
		e.push_back("i");
		e.push_back(pi);
		e.push_back(draw_index - 1);
		rec.push_back(e);
	}
	items.push_back(it);
	return it;
}

void GfxRenderNative::flush() {
	int64_t n = pts.size();
	if (n == 0) return;
	if (range.size() < n) {
		int64_t old = range.size();
		range.resize(n > old * 2 ? n : old * 2);
		int32_t *w = range.ptrw();
		for (int64_t i = old; i < range.size(); i++) w[i] = (int32_t)i;
	}
	PackedInt32Array idx = range.slice(0, n);
	RID trid;
	if (textured && !is_null(tex)) trid = tex.call(S->get_rid);
	seg_used = true;
	RenderingServer::get_singleton()->canvas_item_add_triangle_array(seg, idx, pts, cols,
			textured ? uvs_acc : PackedVector2Array(), PackedInt32Array(), PackedFloat32Array(), trid);
	if (recording) {
		Array e;
		e.push_back("t");
		auto f = rec_index.find(seg.get_id());
		e.push_back(f != rec_index.end() ? f->second : (int64_t)-1);
		e.push_back(pts);
		e.push_back(cols);
		e.push_back(textured ? uvs_acc : PackedVector2Array());
		e.push_back((int64_t)trid.get_id());
		rec.push_back(e);
	}
	st_draws += 1;
	st_tris += n / 3;
	pts = PackedVector2Array();
	cols = PackedColorArray();
	uvs_acc = PackedVector2Array();
}

RID GfxRenderNative::material(int p_blend) {
	if (p_blend != 3 && p_blend != 4 && p_blend != 8 && p_blend != 9) return RID();
	auto it = mat_cache.find(p_blend);
	if (it != mat_cache.end()) return it->second;
	RID r = gd->call(S->_material, p_blend);
	mat_cache[p_blend] = r;
	return r;
}

RID GfxRenderNative::add_material(const Color &p_add) {
	for (auto &e : add_mat_cache) {
		if (e.first == p_add) return e.second;
	}
	RID r = gd->call(S->_add_material, p_add);
	add_mat_cache.push_back({ p_add, r });
	return r;
}

void GfxRenderNative::new_segment(int p_blend, const Color &p_add) {
	flush();
	seg = new_item(container);
	seg_used = false;
	blend = p_blend;
	add_ = p_add;
	RID mat = p_add == Color(0, 0, 0, 0) ? material(p_blend) : add_material(p_add);
	RenderingServer *rs = RenderingServer::get_singleton();
	if (mat.is_valid()) rs->canvas_item_set_material(seg, mat);
	if (repeat_) rs->canvas_item_set_default_texture_repeat(seg, RenderingServer::CANVAS_ITEM_TEXTURE_REPEAT_ENABLED);
	if (recording) {
		Array e;
		e.push_back("m");
		e.push_back((int64_t)items.size() - 1);
		e.push_back(p_blend);
		e.push_back(p_add);
		e.push_back(repeat_);
		rec.push_back(e);
	}
}

void GfxRenderNative::set_record(bool on) {
	recording = on;
	rec = Array();
	rec_index.clear();
}

Array GfxRenderNative::take_record() {
	Array r = rec;
	rec = Array();
	rec_index.clear();
	return r;
}

void GfxRenderNative::rec_group(const RID &item, int mode, double alpha) {
	if (!recording) return;
	Array e;
	e.push_back("g");
	auto f = rec_index.find(item.get_id());
	e.push_back(f != rec_index.end() ? f->second : (int64_t)-1);
	e.push_back(mode);
	e.push_back(alpha);
	rec.push_back(e);
}

void GfxRenderNative::begin(const RID &parent, const Transform2D &p_pixel_xform, int64_t flags) {
	masks_enabled = (flags & 1) != 0;
	cpu_clip = (flags & 2) != 0;
	clip_fast = (flags & 4) != 0;
	rect_snap = (flags & 8) != 0;
	image_snap = (flags & 16) != 0;
	free_items();
	last_slot = RID();
	seg_after_slot = RID();
	slot_container = RID();
	seg_used = false;
	st_draws = 0;
	st_tris = 0;
	map_culled = 0;
	draw_index = 0;
	container = parent;
	tex = Variant();
	tex_id = 0;
	textured = false;
	repeat_ = false;
	groups.clear();
	clip_rects.clear();
	clipping = false;
	pixel_xform = p_pixel_xform;
	pts = PackedVector2Array();
	cols = PackedColorArray();
	uvs_acc = PackedVector2Array();
	new_segment(0);
}

void GfxRenderNative::end() { flush(); }

void GfxRenderNative::emit(const PackedVector2Array &verts, const Color &col, const Variant &p_tex, const PackedVector2Array &uvs,
		const Color &add, bool repeat) {
	emit_v(verts, col, p_tex, oid(p_tex), uvs, add, repeat);
}

void GfxRenderNative::emit_v(PackedVector2Array verts, const Color &col, const Variant &p_tex, uint64_t p_tex_id,
		PackedVector2Array uvs, Color add, bool repeat) {
	bool has_tex = p_tex_id != 0;
	if (clipping) {
		bool has_uv = has_tex && uvs.size() == verts.size();
		clip_tris(verts, uvs, has_uv);
		if (verts.is_empty()) return;
	}
	if (!has_tex) {
		add = Color(0, 0, 0, 0);
		repeat = repeat_;
	}
	if (add != add_ || repeat != repeat_) {
		repeat_ = repeat;
		new_segment(blend, add);
	}
	if (has_tex != textured || p_tex_id != tex_id) {
		flush();
		textured = has_tex;
		tex = has_tex ? p_tex : Variant();
		tex_id = p_tex_id;
	}
	int64_t n = verts.size();
	pts.append_array(verts);
	int64_t c0 = cols.size();
	cols.resize(c0 + n);
	{
		Color *w = cols.ptrw();
		for (int64_t i = 0; i < n; i++) w[c0 + i] = col;
	}
	if (has_tex) {
		if (uvs.size() == n) {
			uvs_acc.append_array(uvs);
		} else {
			int64_t u0 = uvs_acc.size();
			uvs_acc.resize(u0 + n);
			Vector2 *w = uvs_acc.ptrw();
			for (int64_t i = 0; i < n; i++) w[u0 + i] = Vector2();
		}
	}
}

void GfxRenderNative::emit_vertex_colored(const PackedVector2Array &verts, const PackedColorArray &p_cols) {
	if (verts.is_empty()) return;
	if (add_ != Color(0, 0, 0, 0)) new_segment(blend);
	if (textured) {
		flush();
		textured = false;
		tex = Variant();
		tex_id = 0;
	}
	pts.append_array(verts);
	cols.append_array(p_cols);
}

// GfxMapData.draw's loop over one layer's runs ([tile rect, points, colours]): the runs whose tile meets `wv`
// (world space), transformed by `xform`, colours' alpha scaled when alpha < 1 (as emit_vertex_colored of each).
// `cull` (renderer space; empty: none): the parent item's clip rectangle grown by a margin. A triangle wholly beyond
// one of its edges cannot reach a pixel inside the clip and is left out (the radar: most of each visible tile's
// triangles lie outside the 191 x 136 stage; the engine's cost of a triangle array grows with its vertices). The
// triangles kept come out in the same order with the same values.
void GfxRenderNative::emit_map_runs(const Array &runs, const Transform2D &xform, const Rect2 &wv, double alpha, const Rect2 &cull) {
	bool culling = cull.has_area();
	float cx0 = cull.position.x, cy0 = cull.position.y, cx1 = cull.get_end().x, cy1 = cull.get_end().y;
	for (int64_t ri = 0; ri < runs.size(); ri++) {
		Array run = runs[ri];
		Rect2 tr = run[0];
		if (!tr.intersects(wv)) continue;
		PackedVector2Array v = run[1];
		PackedColorArray c = run[2];
		int64_t n = v.size();
		if (n == 0) continue;
		if (add_ != Color(0, 0, 0, 0)) new_segment(blend);
		if (textured) {
			flush();
			textured = false;
			tex = Variant();
			tex_id = 0;
		}
		const Vector2 *r = v.ptr();
		const Color *cr = c.ptr();
		bool scale_a = alpha < 1.0;
		if (!culling || n % 3 != 0 || c.size() != n) {
			int64_t p0 = pts.size();
			pts.resize(p0 + n);
			Vector2 *w = pts.ptrw();
			for (int64_t i = 0; i < n; i++) w[p0 + i] = xform.xform(r[i]);
			if (scale_a) {
				int64_t c0 = cols.size();
				cols.resize(c0 + c.size());
				Color *cw = cols.ptrw();
				for (int64_t i = 0; i < c.size(); i++) {
					Color k = cr[i];
					double a = (double)k.a * alpha;
					k.a = (float)a;
					cw[c0 + i] = k;
				}
			} else {
				cols.append_array(c);
			}
			continue;
		}
		int64_t p0 = pts.size();
		pts.resize(p0 + n);
		cols.resize(p0 + n);
		Vector2 *w = pts.ptrw();
		Color *cw = cols.ptrw();
		int64_t o = p0;
		for (int64_t t = 0; t < n; t += 3) {
			Vector2 a = xform.xform(r[t]), b = xform.xform(r[t + 1]), d = xform.xform(r[t + 2]);
			if ((a.x < cx0 && b.x < cx0 && d.x < cx0) || (a.x > cx1 && b.x > cx1 && d.x > cx1) ||
					(a.y < cy0 && b.y < cy0 && d.y < cy0) || (a.y > cy1 && b.y > cy1 && d.y > cy1)) {
				map_culled += 3;
				continue;
			}
			w[o] = a;
			w[o + 1] = b;
			w[o + 2] = d;
			for (int k = 0; k < 3; k++) {
				Color q = cr[t + k];
				if (scale_a) {
					double qa = (double)q.a * alpha;
					q.a = (float)qa;
				}
				cw[o + k] = q;
			}
			o += 3;
		}
		pts.resize(o);
		cols.resize(o);
	}
}

void GfxRenderNative::begin_group(double alpha) {
	flush();
	GroupFrame f{ container, blend };
	groups.push_back(f);
	RID g = new_item(container);
	RenderingServer *rs = RenderingServer::get_singleton();
	rs->canvas_item_set_canvas_group_mode(g, RenderingServer::CANVAS_GROUP_MODE_TRANSPARENT);
	rs->canvas_item_set_modulate(g, Color(1, 1, 1, (float)alpha));
	rec_group(g, 1, (double)(float)alpha);
	container = g;
	new_segment(f.outer_blend);
}

// Weapon wheel / pause menu round (11-30): a slot in the draw order for a canvas item the caller keeps across renders
// (GfxRenderer's kept text fields). The batch so far is flushed, an empty item takes the next place in the current
// container (the caller parents its kept item under it: a child draws after its parent's own, empty, commands and
// before the next sibling) and the geometry after it goes into a new segment with the same blend and add colour, so
// the order of everything drawn is the order of one batch. Kept items one after another with nothing drawn between them
// get the same slot (fewer items a render); the caller numbers them in their order. None (an invalid RID) where the kept item could not draw
// as the batch would: the CPU clip of a rectilinear mask is on (the batch clips each triangle), the segment has a
// blend-mode material, or a check is recording the op stream.
RID GfxRenderNative::retain_slot() {
	if (clipping || recording || material(blend).is_valid()) return RID();
	// nothing drawn since the last slot (its following segment still empty, same container): the same slot again, the
	// caller orders its children
	if (last_slot.is_valid() && seg == seg_after_slot && container == slot_container && !seg_used && pts.size() == 0) {
		return last_slot;
	}
	flush();
	RID slot = new_item(container);
	new_segment(blend, add_);
	last_slot = slot;
	seg_after_slot = seg;
	slot_container = container;
	return slot;
}

void GfxRenderNative::end_group() {
	if (groups.empty()) return;
	GroupFrame f = groups.back();
	groups.pop_back();
	flush();
	container = f.outer;
	new_segment(f.outer_blend);
}

int GfxRenderNative::dkind(const Variant &o) const {
	Variant s = fld(o, S->script);
	uint64_t id = oid(s);
	if (id == 0) return K_NONE;
	if (id == sid_sprite) return K_SPRITE;
	if (id == sid_shape) return K_SHAPE;
	if (id == sid_text) return K_TEXT;
	return K_NONE;
}

Variant GfxRenderNative::mk_cx(const Cx &cx) {
	return gd->call(S->_mk_cx, cx.mul, cx.add);
}

void GfxRenderNative::draw_levels(const Variant &player, const Array &roots, const Transform2D &base) {
	for (int64_t i = 0; i < roots.size(); i++) {
		draw_sprite(player, roots[i], base, Cx(), false);
	}
}

void GfxRenderNative::draw_obj(const Variant &p, const Variant &o, const Transform2D &parent_m, const Cx &parent_cx) {
	if (!(bool)fld(o, S->visible) || (bool)fld(o, S->removed)) return;
	if (!is_null(fld(o, S->is_mask_of))) return;
	Transform2D om = fld(o, S->matrix);
	Transform2D m = parent_m * om;
	Cx ocx = read_cx(fld(o, S->cxform));
	Cx cx = is_identity(ocx) ? parent_cx : concat(parent_cx, ocx);
	if (cx.mul.a <= 0.0f && cx.add.a <= 0.0f) return;
	int bm = (int)(int64_t)fld(o, S->blend_mode);
	bool blend_changed = bm > 1 && bm != blend;
	int saved_blend = blend;
	if (blend_changed) new_segment(bm);
	int k = dkind(o);
	Variant mc = fld(o, S->mask_clip);
	if (!is_null(mc) && !(bool)fld(mc, S->removed)) {
		// _masked: the mask clip's world transform comes from its own parent chain
		Variant mp = fld(mc, S->parent);
		Transform2D mm = is_null(mp) ? Transform2D() : (Transform2D)mp.call(S->world_matrix);
		std::vector<Variant> objs{ o };
		masked_with(p, mc, mm, objs, m, cx, k == K_SPRITE ? 1 : (k == K_SHAPE ? 2 : (k == K_TEXT ? 3 : 4)));
	} else {
		draw_content(p, o, k, m, cx);
	}
	if (blend_changed) new_segment(saved_blend);
}

void GfxRenderNative::draw_content(const Variant &p, const Variant &o, int k, const Transform2D &m, const Cx &cx) {
	if (k == K_SPRITE) {
		draw_sprite(p, o, m, cx, true);
	} else if (k == K_SHAPE) {
		draw_shape(p, o, m, cx);
	} else if (k == K_TEXT) {
		gd->call(S->_draw_text, p, o, m, mk_cx(cx));
	}
}

void GfxRenderNative::run_body(const Variant &p, const std::vector<Variant> &objs, const Transform2D &m, const Cx &cx,
		int body_mode) {
	if (body_mode == 0) {
		for (const Variant &mo : objs) draw_obj(p, mo, m, cx);
	} else if (body_mode >= 1 && body_mode <= 3) {
		draw_content(p, objs[0], body_mode, m, cx);
	}
}

void GfxRenderNative::draw_sprite(const Variant &p, const Variant &s, Transform2D m, Cx cx, bool already) {
	if (!already) {
		if (!(bool)fld(s, S->visible)) return;
		Transform2D sm = fld(s, S->matrix);
		m = m * sm;
		Cx scx = read_cx(fld(s, S->cxform));
		if (!is_identity(scx)) cx = concat(cx, scx);
	}
	Variant cd = fld(s, S->custom_draw);
	if (cd.get_type() == Variant::CALLABLE) {
		Callable c = cd;
		if (c.is_valid()) c.call(Variant(gd), m, mk_cx(cx));
	}
	Variant g = fld(s, S->graphics);
	Variant def = fld(s, S->def);
	if (!is_null(g)) {
		Array draws = fld(g, S->draws);
		for (int64_t i = 0; i < draws.size(); i++) draw_draw(p, def, draws[i], m, cx);
	}
	if (fld(s, S->scale9).get_type() != Variant::NIL) {
		draw_sprite_scale9(p, s, m, cx);
		return;
	}
	Array ch = fld(s, S->children);
	int64_t i = 0;
	int64_t n = ch.size();
	while (i < n) {
		Variant c = ch[i];
		int64_t cdp = (int64_t)fld(c, S->clip_depth);
		if (cdp > 0 && (bool)fld(c, S->visible)) {
			// timeline mask: siblings in (depth, clip_depth]
			int64_t j = i + 1;
			std::vector<Variant> masked;
			while (j < n) {
				Variant cj = ch[j];
				if ((int64_t)fld(cj, S->depth) > cdp) break;
				masked.push_back(cj);
				j += 1;
			}
			masked_with(p, c, m, masked, m, cx, 0);
			i = j;
			continue;
		} else if (cdp > 0) {
			i += 1;
			continue;
		}
		draw_obj(p, c, m, cx);
		i += 1;
	}
}

void GfxRenderNative::masked_with(const Variant &p, const Variant &mask, const Transform2D &parent_m,
		const std::vector<Variant> &objs, const Transform2D &body_m, const Cx &body_cx, int body_mode) {
	if (!masks_enabled) {
		run_body(p, objs, body_m, body_cx, body_mode);
		return;
	}
	Transform2D mmat = fld(mask, S->matrix);
	Transform2D mm = parent_m * mmat;
	std::vector<Rect2> rects;
	if (cpu_clip) mask_rects(mask, mm, rects);
	if (!rects.empty()) {
		std::vector<Rect2> outer_rects = clip_rects;
		bool outer_clipping = clipping;
		if (clipping) {
			std::vector<Rect2> both;
			for (const Rect2 &a : outer_rects) {
				for (const Rect2 &b : rects) {
					Rect2 r = a.intersection(b);
					if (r.has_area()) both.push_back(r);
				}
			}
			clip_rects = both;
		} else {
			clip_rects = rects;
		}
		clipping = true;
		run_body(p, objs, body_m, body_cx, body_mode);
		clip_rects = outer_rects;
		clipping = outer_clipping;
		return;
	}
	flush();
	RID outer = container;
	int outer_blend = blend;
	RID mitem = new_item(outer);
	RenderingServer::get_singleton()->canvas_item_set_canvas_group_mode(mitem, RenderingServer::CANVAS_GROUP_MODE_CLIP_ONLY);
	rec_group(mitem, 2, 1.0);
	seg = mitem;
	tex = Variant();
	tex_id = 0;
	textured = false;
	draw_mask_geometry(mask, mm);
	flush();
	container = mitem;
	new_segment(outer_blend);
	run_body(p, objs, body_m, body_cx, body_mode);
	flush();
	container = outer;
	new_segment(outer_blend);
}

void GfxRenderNative::draw_mask_geometry(const Variant &o, const Transform2D &m) {
	int k = dkind(o);
	if (k == K_SPRITE) {
		Variant g = fld(o, S->graphics);
		if (!is_null(g)) {
			Array draws = fld(g, S->draws);
			for (int64_t i = 0; i < draws.size(); i++) {
				PackedVector2Array v = fld(draws[i], S->verts);
				emit_v(snap_rect(xform_arr(m, v)), Color(1, 1, 1, 1), Variant(), 0, PackedVector2Array(), Color(0, 0, 0, 0), false);
			}
		}
		Array ch = fld(o, S->children);
		for (int64_t i = 0; i < ch.size(); i++) {
			Variant co = ch[i];
			if ((int64_t)fld(co, S->clip_depth) > 0) continue;
			Transform2D cm = fld(co, S->matrix);
			draw_mask_geometry(co, m * cm);
		}
	} else if (k == K_SHAPE) {
		Array draws = fld(o, S->draws);
		for (int64_t i = 0; i < draws.size(); i++) {
			PackedVector2Array v = fld(draws[i], S->verts);
			emit_v(snap_rect(xform_arr(m, v)), Color(1, 1, 1, 1), Variant(), 0, PackedVector2Array(), Color(0, 0, 0, 0), false);
		}
	} else if (k == K_TEXT) {
		Rect2 r = fld(o, S->rect);
		PackedVector2Array q;
		q.resize(6);
		Vector2 *w = q.ptrw();
		Vector2 e = r.get_end();
		w[0] = r.position;
		w[1] = Vector2(e.x, r.position.y);
		w[2] = e;
		w[3] = r.position;
		w[4] = e;
		w[5] = Vector2(r.position.x, e.y);
		emit_v(snap_rect(xform_arr(m, q)), Color(1, 1, 1, 1), Variant(), 0, PackedVector2Array(), Color(0, 0, 0, 0), false);
	}
}

bool GfxRenderNative::mask_rects(const Variant &o, const Transform2D &m, std::vector<Rect2> &out) {
	out.clear();
	PackedVector2Array tris;
	if (!collect_mask_tris(o, m, tris) || tris.is_empty()) return false;
	if (absd((double)pixel_xform.columns[0].y) > 0.0001 || absd((double)pixel_xform.columns[1].x) > 0.0001) return false;
	PackedVector2Array snapped = snap_rect(tris);
	if (snapped == tris && rect_snap) return false;   // not rectilinear (the snap left it alone)
	std::vector<std::string> keys;
	std::unordered_map<std::string, std::pair<Rect2, int>> boxes;
	const Vector2 *sp = snapped.ptr();
	for (int64_t t = 0; t + 2 < snapped.size(); t += 3) {
		Rect2 r = tri_box(sp[t], sp[t + 1], sp[t + 2]);
		char buf[160];
		snprintf(buf, sizeof(buf), "%.3f,%.3f,%.3f,%.3f", (double)r.position.x, (double)r.position.y, (double)r.size.x,
				(double)r.size.y);
		std::string k(buf);
		auto it = boxes.find(k);
		if (it == boxes.end()) {
			keys.push_back(k);
			boxes[k] = { r, 1 };
		} else {
			it->second.second += 1;   // (GDScript stores the latest rect of the key)
			it->second.first = r;
		}
	}
	for (const std::string &k : keys) {
		auto &e = boxes[k];
		if (e.second % 2 != 0) {
			out.clear();
			return false;   // a lone triangle: not a rectangle
		}
		out.push_back(e.first);
	}
	return true;
}

bool GfxRenderNative::collect_mask_tris(const Variant &o, const Transform2D &m, PackedVector2Array &out) {
	int k = dkind(o);
	if (k == K_SPRITE) {
		Variant g = fld(o, S->graphics);
		if (!is_null(g)) {
			Array draws = fld(g, S->draws);
			for (int64_t i = 0; i < draws.size(); i++) {
				PackedVector2Array v = fld(draws[i], S->verts);
				out.append_array(xform_arr(m, v));
			}
		}
		Array ch = fld(o, S->children);
		for (int64_t i = 0; i < ch.size(); i++) {
			Variant co = ch[i];
			if ((int64_t)fld(co, S->clip_depth) > 0) continue;
			Transform2D cm = fld(co, S->matrix);
			if (!collect_mask_tris(co, m * cm, out)) return false;
		}
		return true;
	} else if (k == K_SHAPE) {
		Array draws = fld(o, S->draws);
		for (int64_t i = 0; i < draws.size(); i++) {
			PackedVector2Array v = fld(draws[i], S->verts);
			out.append_array(xform_arr(m, v));
		}
		return true;
	}
	return false;   // text field masks keep the canvas group
}

int GfxRenderNative::clip_fast_test(const PackedVector2Array &verts) const {
	int64_t n = verts.size();
	if (n < 3 || n % 3 != 0) return -1;
	const Vector2 *v = verts.ptr();
	Vector2 lo = v[0];
	Vector2 hi = v[0];
	for (int64_t i = 0; i < n; i++) {
		lo = lo.min(v[i]);
		hi = hi.max(v[i]);
	}
	Rect2 bb(lo, hi - lo);
	double hp = 0.5 / maxd(absd((double)pixel_xform.columns[1].y), 1e-6);
	bool inside = false;
	int touches = 0;
	double lo_a = (double)lo.y - hp;
	lo_a = lo_a - 0.001;
	double hi_a = (double)hi.y + hp;
	hi_a = hi_a + 0.001;
	for (const Rect2 &r : clip_rects) {
		double py = (double)r.position.y;
		double ey = (double)r.get_end().y;
		if ((py >= lo_a && py <= hi_a) || (ey >= lo_a && ey <= hi_a)) return -1;
		if (r.encloses(bb)) inside = true;
		if (bb.intersects(r) || r.grow(0.001f).intersects(bb, true)) touches += 1;
	}
	if (inside && touches == 1) return 1;
	if (touches == 0) return 0;
	return -1;
}

void GfxRenderNative::clip_tris(PackedVector2Array &verts, PackedVector2Array &uvs, bool has_uv) {
	int fast = clip_fast ? clip_fast_test(verts) : -1;
	if (fast == 1) {
		if (!has_uv) uvs = PackedVector2Array();
		return;
	}
	PackedVector2Array ov, ou;
	if (fast == 0) {
		verts = ov;
		uvs = ou;
		return;
	}
	const Vector2 *vp = verts.ptr();
	const Vector2 *up = has_uv ? uvs.ptr() : nullptr;
	int64_t n = verts.size();
	double hp = 0.5 / maxd(absd((double)pixel_xform.columns[1].y), 1e-6);
	struct PV {
		Vector2 p, u;
	};
	std::vector<PV> poly, res;
	for (int64_t t = 0; t < n - 2; t += 3) {
		Vector2 a = vp[t], b = vp[t + 1], c = vp[t + 2];
		bool rl = (absd((double)a.x - (double)b.x) < 0.001 || absd((double)b.x - (double)c.x) < 0.001 ||
						  absd((double)a.x - (double)c.x) < 0.001) &&
				(absd((double)a.y - (double)b.y) < 0.001 || absd((double)b.y - (double)c.y) < 0.001 ||
						absd((double)a.y - (double)c.y) < 0.001);
		if (rl) {
			for (const Rect2 &r : clip_rects) {
				Vector2 *vs[3] = { &a, &b, &c };
				float ry0 = r.position.y;
				float ry1 = r.get_end().y;
				for (int i = 0; i < 3; i++) {
					Vector2 &q = *vs[i];
					if (absd((double)q.y - (double)ry0) <= hp) {
						q.y = ry0;
					} else if (absd((double)q.y - (double)ry1) <= hp) {
						q.y = ry1;
					}
				}
			}
		}
		Rect2 bb = tri_box(a, b, c);
		for (const Rect2 &r : clip_rects) {
			if (!bb.intersects(r)) continue;
			if (r.encloses(bb)) {
				ov.push_back(a);
				ov.push_back(b);
				ov.push_back(c);
				if (has_uv) {
					ou.push_back(up[t]);
					ou.push_back(up[t + 1]);
					ou.push_back(up[t + 2]);
				}
				continue;
			}
			// Sutherland-Hodgman against the rectangle's four edges
			poly.clear();
			poly.push_back({ a, has_uv ? up[t] : Vector2() });
			poly.push_back({ b, has_uv ? up[t + 1] : Vector2() });
			poly.push_back({ c, has_uv ? up[t + 2] : Vector2() });
			for (int e = 0; e < 4; e++) {
				if (poly.size() < 3) break;
				res.clear();
				size_t ps = poly.size();
				for (size_t i = 0; i < ps; i++) {
					const PV &p0 = poly[i];
					const PV &p1 = poly[(i + 1) % ps];
					double d0 = edge_dist(e, p0.p, r);
					double d1 = edge_dist(e, p1.p, r);
					if (d0 >= 0.0) res.push_back(p0);
					if ((d0 >= 0.0) != (d1 >= 0.0)) {
						double den = d0 - d1;
						double f = d0 / den;
						res.push_back({ p0.p.lerp(p1.p, (real_t)f), p0.u.lerp(p1.u, (real_t)f) });
					}
				}
				poly.swap(res);
			}
			if (poly.size() < 3) continue;
			for (size_t i = 1; i + 1 < poly.size(); i++) {
				ov.push_back(poly[0].p);
				ov.push_back(poly[i].p);
				ov.push_back(poly[i + 1].p);
				if (has_uv) {
					ou.push_back(poly[0].u);
					ou.push_back(poly[i].u);
					ou.push_back(poly[i + 1].u);
				}
			}
		}
	}
	verts = ov;
	uvs = ou;
}

PackedVector2Array GfxRenderNative::snap_rect(const PackedVector2Array &v) const {
	int64_t n = v.size();
	if (!rect_snap || n < 3 || n % 3 != 0 || n > 600) return v;
	if (absd((double)pixel_xform.columns[0].y) > 0.0001 || absd((double)pixel_xform.columns[1].x) > 0.0001) return v;
	PackedVector2Array px = xform_arr(pixel_xform, v);
	const Vector2 *p = px.ptr();
	for (int64_t t = 0; t < n; t += 3) {
		const Vector2 &a = p[t], &b = p[t + 1], &c = p[t + 2];
		bool sx = absd((double)a.x - (double)b.x) < 0.001 || absd((double)b.x - (double)c.x) < 0.001 ||
				absd((double)a.x - (double)c.x) < 0.001;
		bool sy = absd((double)a.y - (double)b.y) < 0.001 || absd((double)b.y - (double)c.y) < 0.001 ||
				absd((double)a.y - (double)c.y) < 0.001;
		if (!(sx && sy)) return v;
		double w = maxd(maxd((double)a.x, (double)b.x), (double)c.x) - mind(mind((double)a.x, (double)b.x), (double)c.x);
		double h = maxd(maxd((double)a.y, (double)b.y), (double)c.y) - mind(mind((double)a.y, (double)b.y), (double)c.y);
		if (w < 1.0 || h < 1.0) return v;
	}
	Vector2 *w = px.ptrw();
	for (int64_t i = 0; i < n; i++) {
		double x = (double)w[i].x - 0.5;
		double y = (double)w[i].y - 0.5;
		w[i] = Vector2((real_t)std::ceil(x), (real_t)std::ceil(y));
	}
	return xform_arr(pixel_xform.affine_inverse(), px);
}

PackedVector2Array GfxRenderNative::snap_image(const PackedVector2Array &v) const {
	if (!image_snap || v.size() != 6) return v;
	if (absd((double)pixel_xform.columns[0].y) > 0.0001 || absd((double)pixel_xform.columns[1].x) > 0.0001) return v;
	PackedVector2Array px = xform_arr(pixel_xform, v);
	Rect2 r(px[0], Vector2());
	for (int64_t i = 0; i < px.size(); i++) r = r.expand(px[i]);
	Vector2 e = v[1] - v[0];
	double mrot = mind(absd((double)e.x), absd((double)e.y));
	if (absd(mrot) > 0.0001 || (double)r.size.x < 1.0 || (double)r.size.y < 1.0) return v;
	double sxr = (double)r.size.x - std::round((double)r.size.x);
	double syr = (double)r.size.y - std::round((double)r.size.y);
	if (absd(sxr) < 0.01 && absd(syr) < 0.01) return v;
	double ox = (double)r.position.x + 0.51;
	double oy = (double)r.position.y + 0.51;
	Vector2 o((real_t)std::floor(ox), (real_t)std::floor(oy));
	Vector2 s((real_t)std::round((double)r.size.x), (real_t)std::round((double)r.size.y));
	Vector2 *w = px.ptrw();
	for (int64_t i = 0; i < px.size(); i++) w[i] = o + (w[i] - r.position) / r.size * s;
	return xform_arr(pixel_xform.affine_inverse(), px);
}

Variant GfxRenderNative::resolve_tex(const Variant &p, const Variant &def, const Variant &d) {
	if (is_null(def)) return fld(d, S->texture);
	if ((bool)fld(d, S->resolved)) return fld(d, S->texture);
	Variant pv = p;
	return pv.call(S->resolve_draw_texture, def, d);
}

void GfxRenderNative::draw_draw(const Variant &p, const Variant &def, const Variant &d, const Transform2D &m, const Cx &cx) {
	int64_t kind = (int64_t)fld(d, S->kind);
	if (kind == 0) {
		Color col = apply(cx, (Color)fld(d, S->color));
		if (col.a <= 0.0f) return;
		PackedVector2Array v = fld(d, S->verts);
		emit_v(xform_arr(m, v), col, Variant(), 0, PackedVector2Array(), Color(0, 0, 0, 0), false);
	} else {
		Variant t = resolve_tex(p, def, d);
		Color col2(cx.mul.r, cx.mul.g, cx.mul.b, cx.mul.a);
		uint64_t tid = oid(t);
		if (tid == 0) return;
		PackedVector2Array v0 = fld(d, S->verts);
		PackedVector2Array v = xform_arr(m, v0);
		if ((bool)fld(d, S->snap)) v = snap_image(v);
		PackedVector2Array uv = fld(d, S->uvs);
		emit_v(v, col2, t, tid, uv, cx.add, (bool)fld(d, S->repeat));
	}
}

void GfxRenderNative::draw_shape(const Variant &p, const Variant &s, const Transform2D &m, const Cx &cx) {
	Array draws = fld(s, S->draws);
	String kind = fld(s, S->kind);
	if (kind == S->morph && (int64_t)fld(s, S->ratio) > 32767) {
		Array de = fld(s, S->draws_end);
		if (!de.is_empty()) draws = de;
	}
	Variant def = fld(s, S->def);
	Variant sc9 = fld(s, S->scale9);
	if (sc9.get_type() != Variant::NIL && kind == S->shape) {
		scale9_draws(p, def, fld(s, S->draws), Transform2D(), sc9, fld(s, S->rect), m, cx);
		return;
	}
	for (int64_t i = 0; i < draws.size(); i++) draw_draw(p, def, draws[i], m, cx);
	Array glyphs = fld(s, S->glyphs);
	for (int64_t i = 0; i < glyphs.size(); i++) {
		Array g = glyphs[i];
		Variant font = g[0];
		if (is_null(font)) continue;
		Dictionary fg = fld(font, StringName("glyphs"));
		Variant gl = fg.get((int64_t)g[4], Variant());
		if (gl.get_type() == Variant::NIL) continue;
		double sc = (double)g[1];
		sc = sc / (double)fld(font, S->em);
		Transform2D tm = g[5];
		Transform2D gx(Vector2((real_t)sc, 0), Vector2(0, (real_t)sc), Vector2());
		Vector2 pos = g[3];
		Transform2D full = m * Transform2D(tm.columns[0], tm.columns[1], pos) * gx;
		Array gla = gl;
		PackedVector2Array tris = gla[1];
		emit_v(xform_arr(full, tris), apply(cx, (Color)g[2]), Variant(), 0, PackedVector2Array(), Color(0, 0, 0, 0), false);
	}
}

void GfxRenderNative::draw_sprite_scale9(const Variant &p, const Variant &s, const Transform2D &m, const Cx &cx) {
	Rect2 b;
	bool first = true;
	Array ch = fld(s, S->children);
	for (int64_t i = 0; i < ch.size(); i++) {
		Variant o = ch[i];
		if (dkind(o) == K_SHAPE && (bool)fld(o, S->visible)) {
			Transform2D om = fld(o, S->matrix);
			Rect2 r = om.xform((Rect2)fld(o, S->rect));
			b = first ? r : b.merge(r);
			first = false;
		}
	}
	Rect2 g9 = fld(s, S->scale9);
	for (int64_t i = 0; i < ch.size(); i++) {
		Variant o = ch[i];
		if (!(bool)fld(o, S->visible)) continue;
		if (dkind(o) == K_SHAPE && String(fld(o, S->kind)) == S->shape) {
			Cx ocx0 = read_cx(fld(o, S->cxform));
			Cx ocx = is_identity(ocx0) ? cx : concat(cx, ocx0);
			scale9_draws(p, fld(o, S->def), fld(o, S->draws), fld(o, S->matrix), g9, b, m, ocx);
		} else {
			draw_obj(p, o, m, cx);
		}
	}
}

void GfxRenderNative::scale9_draws(const Variant &p, const Variant &def, const Array &draws, const Transform2D &local,
		const Rect2 &g, const Rect2 &b, const Transform2D &m, const Cx &cx) {
	double sx = (double)Vector2(m.columns[0].x, m.columns[0].y).length();
	double sy = (double)Vector2(m.columns[1].x, m.columns[1].y).length();
	if (sx <= 0.0 || sy <= 0.0) return;
	double bpx = b.position.x, bpy = b.position.y, bsx = b.size.x, bsy = b.size.y;
	double lx0 = (double)g.position.x - bpx;
	double lx1 = (double)b.get_end().x - (double)g.get_end().x;
	double ly0 = (double)g.position.y - bpy;
	double ly1 = (double)b.get_end().y - (double)g.get_end().y;
	double tw = bsx * sx;
	double th = bsy * sy;
	double mw = tw - lx0;
	mw = mw - lx1;
	double mid_w = maxd(mw, 0.0);
	double mh = th - ly0;
	mh = mh - ly1;
	double mid_h = maxd(mh, 0.0);
	Transform2D unscaled(m.columns[0] / (real_t)sx, m.columns[1] / (real_t)sy, m.columns[2]);
	double xr = bsx - lx1;   // b.size.x - lx1
	double yr = bsy - ly1;
	double dxw = bsx - lx0;
	dxw = dxw - lx1;
	double dyh = bsy - ly0;
	dyh = dyh - ly1;
	double kx = mid_w / maxd(dxw, 0.001);
	double ky = mid_h / maxd(dyh, 0.001);
	for (int64_t di = 0; di < draws.size(); di++) {
		Variant dd = draws[di];
		PackedVector2Array v0 = fld(dd, S->verts);
		PackedVector2Array v = xform_arr(local, v0);
		Vector2 *w = v.ptrw();
		for (int64_t i = 0; i < v.size(); i++) {
			Vector2 q = w[i];
			double x = (double)q.x - bpx;
			double y = (double)q.y - bpy;
			if (x <= lx0) {
			} else if (x >= xr) {
				double t = lx0 + mid_w;
				double u = x - xr;
				x = t + u;
			} else {
				double u = x - lx0;
				u = u * kx;
				x = lx0 + u;
			}
			if (y <= ly0) {
			} else if (y >= yr) {
				double t = ly0 + mid_h;
				double u = y - yr;
				y = t + u;
			} else {
				double u = y - ly0;
				u = u * ky;
				y = ly0 + u;
			}
			double ox = bpx * sx;
			ox = x + ox;
			double oy = bpy * sy;
			oy = y + oy;
			w[i] = Vector2((real_t)ox, (real_t)oy);
		}
		int64_t kind = (int64_t)fld(dd, S->kind);
		if (kind == 0) {
			emit_v(xform_arr(unscaled, v), apply(cx, (Color)fld(dd, S->color)), Variant(), 0, PackedVector2Array(),
					Color(0, 0, 0, 0), false);
		} else {
			Variant pv = p;
			Variant t = pv.call(S->resolve_draw_texture, def, dd);
			uint64_t tid = oid(t);
			if (tid != 0) {
				emit_v(xform_arr(unscaled, v), Color(cx.mul.r, cx.mul.g, cx.mul.b, cx.mul.a), t, tid, fld(dd, S->uvs), cx.add,
						(bool)fld(dd, S->repeat));
			}
		}
	}
}
