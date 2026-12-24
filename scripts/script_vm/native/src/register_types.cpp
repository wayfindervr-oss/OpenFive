#include "native_mem.h"
#include "qc_engine_synth.h"
#include "ysc_vm_native.h"

#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

using namespace godot;

static void initialize_ysc(ModuleInitializationLevel level) {
	if (level != MODULE_INITIALIZATION_LEVEL_SCENE) return;
	GDREGISTER_CLASS(YscVmNative);
	GDREGISTER_CLASS(NativeMem);   // memory round 4 (11-01): native memory diagnostics
	GDREGISTER_CLASS(QcEngineSynth);   // main-thread round 4 (11-10): the engine sound's grain loop
}

static void uninitialize_ysc(ModuleInitializationLevel level) {
	(void)level;
}

extern "C" {
GDExtensionBool GDE_EXPORT ysc_library_init(GDExtensionInterfaceGetProcAddress get_proc_address,
		GDExtensionClassLibraryPtr library, GDExtensionInitialization *initialization) {
	GDExtensionBinding::InitObject init_obj(get_proc_address, library, initialization);
	init_obj.register_initializer(initialize_ysc);
	init_obj.register_terminator(uninitialize_ysc);
	init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_obj.init();
}
}
