// AVM1 (ActionScript 1/2) interpreter core as a GDExtension: the hot loop of scripts/ui/as/avm1.gd (opcode
// dispatch, stack, registers, scope chain, member lookup on the AS objects, calls) with the same semantics.
// The objects stay the GDScript classes (AsObject, AsArray, AsFunction, AsSuper, AsClip): the core reads their
// fields and only calls into GDScript for display properties, the built-ins (native_fn Callables) and the rare
// paths. Clean-room from Adobe's public "SWF File Format Specification" v19 (chapter 5) like avm1.gd; the
// reference is avm1.gd itself (QC_NATIVE_AVM1=0 runs it).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <memory>

namespace avm1 {
struct FnInfo;
class Vm;
}  // namespace avm1

// The native half of a bytecode AsFunction (DefineFunction / DefineFunction2 made by the native core):
// AsFunction.native_data holds it.
class Avm1FnData : public godot::RefCounted {
	GDCLASS(Avm1FnData, godot::RefCounted)

protected:
	static void _bind_methods() {}

public:
	std::shared_ptr<avm1::FnInfo> info;
};

class Avm1Native : public godot::RefCounted {
	GDCLASS(Avm1Native, godot::RefCounted)

protected:
	static void _bind_methods();

public:
	Avm1Native();
	~Avm1Native();
	bool setup(godot::Object *vm, const godot::Dictionary &cfg);
	void run_timeline(const godot::Array &ops, const godot::Variant &target, const godot::Variant &movie);
	godot::Variant call_function(const godot::Variant &fn, const godot::Variant &this_obj, const godot::Array &args,
			const godot::Variant &home);
	godot::Variant construct(const godot::Variant &ctor, const godot::Array &args);
	godot::Variant call_method_on(const godot::Variant &obj, const godot::String &name, const godot::Array &args);
	void reset_steps();
	godot::Dictionary stats();
	// memory round 2 (10-31): live counts of the native core's structures across every VM (activations, scope nodes,
	// bytecode functions, decoded blocks and their instructions)
	static godot::Dictionary mem_stats();
	// memory round 2 (10-31): empties the per-object field cache (a torn-down VM's dictionaries let go at once)
	static void flush_object_cache();
	void clear_stats();
	void set_profile(int mode);
	void enter_frame_walk(const godot::Array &roots, godot::Object *player, const godot::Dictionary &clip_events);
	void advance_walk_levels(const godot::Array &roots);
	void set_enter_fast(bool on);  // (checks) the walk's lookup: true the fast one (default unless QC_ENTER_FAST=0)
	void set_skip_same(bool on);   // (checks) same-value _alpha / _visible writes leave the movie clean (QC_GFX_SKIP_SAME)
	void set_enter_index(bool on); // (checks) the onEnterFrame index (default unless QC_ENTER_INDEX=0)
	int64_t enter_index_visited(); // (checks) clips the indexed walks visited so far

private:
	avm1::Vm *vm = nullptr;
	void *enter_plan = nullptr;    // the onEnterFrame index (EnterPlan, avm1_native.cpp)
	int64_t enter_visited = 0;
	void free_enter_plan();
};
