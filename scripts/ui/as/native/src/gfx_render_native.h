// The hot path of scripts/ui/gfx_renderer.gd (GfxRenderer) as native code: the display-list traversal of a
// GfxPlayer (sprites, shapes, static text glyphs, timeline / setMask masks, scale-9 grids, blend segments),
// colour transforms, the CPU stencil clip and the triangle batching into RenderingServer canvas items. The
// display objects stay the GDScript classes (GfxSprite, GfxShapeInst, GfxTextField, GfxDraw, GfxCxform): their
// fields are read here; text fields and custom draws (the radar map) call back into gfx_renderer.gd, whose
// _emit / group / emit_vertex_colored come back here. Same arithmetic as gfx_renderer.gd (float32 vector maths
// through the engine's own types, GDScript's scalar maths in double), so the output is bit-identical;
// gfx_renderer.gd stays the reference (QC_NATIVE_GFX=0).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/variant/transform2d.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <unordered_map>
#include <vector>

class GfxRenderNative : public godot::RefCounted {
	GDCLASS(GfxRenderNative, godot::RefCounted)

protected:
	static void _bind_methods();

public:
	struct Cx {
		godot::Color mul = godot::Color(1, 1, 1, 1);
		godot::Color add = godot::Color(0, 0, 0, 0);
	};

	GfxRenderNative();
	~GfxRenderNative();

	void setup(const godot::Dictionary &cfg);
	void bind_owner(godot::Object *gd);
	void begin(const godot::RID &parent, const godot::Transform2D &pixel_xform, int64_t flags);
	void draw_levels(const godot::Variant &player, const godot::Array &roots, const godot::Transform2D &base);
	void end();
	void free_items();
	void emit(const godot::PackedVector2Array &verts, const godot::Color &col, const godot::Variant &tex,
			const godot::PackedVector2Array &uvs, const godot::Color &add, bool repeat);
	void emit_vertex_colored(const godot::PackedVector2Array &verts, const godot::PackedColorArray &cols);
	void emit_map_runs(const godot::Array &runs, const godot::Transform2D &xform, const godot::Rect2 &wv, double alpha,
			const godot::Rect2 &cull);
	void flush();
	void begin_group(double alpha);
	void end_group();
	godot::Dictionary get_stats() const;
	int item_count() const { return (int)items.size(); }
	godot::RID retain_slot();
	void set_record(bool on);
	godot::Array take_record();

private:
	godot::Object *gd = nullptr;   // the owning GfxRenderer (callbacks: _draw_text, _material, _add_material, _mk_cx)
	godot::Transform2D pixel_xform;
	std::vector<godot::RID> items;
	godot::PackedInt32Array range;
	godot::RID seg, container;
	// retain_slot: the last slot, the segment made right after it and its container; whether that segment got geometry
	godot::RID last_slot, seg_after_slot, slot_container;
	bool seg_used = false;
	int draw_index = 0;
	godot::PackedVector2Array pts, uvs_acc;
	godot::PackedColorArray cols;
	godot::Variant tex;            // current batch texture (null or a Texture2D)
	uint64_t tex_id = 0;
	bool textured = false;
	int blend = 0;
	bool repeat_ = false;
	godot::Color add_ = godot::Color(0, 0, 0, 0);
	std::vector<godot::Rect2> clip_rects;
	bool clipping = false;
	int64_t st_draws = 0, st_tris = 0, map_culled = 0;
	std::unordered_map<int, godot::RID> mat_cache;
	std::vector<std::pair<godot::Color, godot::RID>> add_mat_cache;
	struct GroupFrame {
		godot::RID outer;
		int outer_blend;
	};
	std::vector<GroupFrame> groups;
	// switches (gfx_renderer.gd's statics, read at setup)
	bool masks_enabled = true, cpu_clip = true, clip_fast = true, rect_snap = true, image_snap = true;
	uint64_t sid_sprite = 0, sid_shape = 0, sid_text = 0;
	// QC_GFX_DUAL check: the op stream (items, segments, groups, triangle batches) for comparison with the GDScript's
	bool recording = false;
	godot::Array rec;
	std::unordered_map<int64_t, int64_t> rec_index;
	void rec_group(const godot::RID &item, int mode, double alpha);

	godot::RID new_item(const godot::RID &parent);
	void new_segment(int p_blend, const godot::Color &p_add = godot::Color(0, 0, 0, 0));
	godot::RID material(int p_blend);
	godot::RID add_material(const godot::Color &p_add);
	void emit_v(godot::PackedVector2Array verts, const godot::Color &col, const godot::Variant &p_tex, uint64_t p_tex_id,
			godot::PackedVector2Array uvs, godot::Color add, bool repeat);
	int dkind(const godot::Variant &o) const;
	godot::Variant mk_cx(const Cx &cx);
	void draw_obj(const godot::Variant &p, const godot::Variant &o, const godot::Transform2D &parent_m, const Cx &parent_cx);
	void draw_content(const godot::Variant &p, const godot::Variant &o, int k, const godot::Transform2D &m, const Cx &cx);
	void draw_sprite(const godot::Variant &p, const godot::Variant &s, godot::Transform2D m, Cx cx, bool already);
	void masked_with(const godot::Variant &p, const godot::Variant &mask, const godot::Transform2D &parent_m,
			const std::vector<godot::Variant> &objs, const godot::Transform2D &body_m, const Cx &body_cx, int body_mode);
	void run_body(const godot::Variant &p, const std::vector<godot::Variant> &objs, const godot::Transform2D &m, const Cx &cx,
			int body_mode);
	void draw_mask_geometry(const godot::Variant &o, const godot::Transform2D &m);
	bool mask_rects(const godot::Variant &o, const godot::Transform2D &m, std::vector<godot::Rect2> &out);
	bool collect_mask_tris(const godot::Variant &o, const godot::Transform2D &m, godot::PackedVector2Array &out);
	void clip_tris(godot::PackedVector2Array &verts, godot::PackedVector2Array &uvs, bool has_uv);
	int clip_fast_test(const godot::PackedVector2Array &verts) const;
	godot::PackedVector2Array snap_rect(const godot::PackedVector2Array &v) const;
	godot::PackedVector2Array snap_image(const godot::PackedVector2Array &v) const;
	void draw_draw(const godot::Variant &p, const godot::Variant &def, const godot::Variant &d, const godot::Transform2D &m,
			const Cx &cx);
	void draw_shape(const godot::Variant &p, const godot::Variant &s, const godot::Transform2D &m, const Cx &cx);
	void draw_sprite_scale9(const godot::Variant &p, const godot::Variant &s, const godot::Transform2D &m, const Cx &cx);
	void scale9_draws(const godot::Variant &p, const godot::Variant &def, const godot::Array &draws, const godot::Transform2D &local,
			const godot::Rect2 &g, const godot::Rect2 &b, const godot::Transform2D &m, const Cx &cx);
	godot::Variant resolve_tex(const godot::Variant &p, const godot::Variant &def, const godot::Variant &d);
};
