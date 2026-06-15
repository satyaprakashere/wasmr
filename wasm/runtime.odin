package wasm

import "core:fmt"

Store :: struct {
	funcs:    [dynamic]FunctionInstance,
	tables:   [dynamic]TableInstance,
	memories: [dynamic]MemoryInstance,
	globals:  [dynamic]GlobalInstance,
}

ModuleInstance :: struct {
	types:          []FuncType,
	func_indices:   []u32, // store indices
	table_indices:  []u32, // store indices
	mem_indices:    []u32, // store indices
	global_indices: []u32, // store indices
	exports:        map[string]ExportInstance,
}

ExportInstance :: struct {
	kind:  ExportKind,
	index: u32, // store index
}

FunctionInstance :: struct {
	type: FuncType,
	kind: union {
		WasmFunc,
		HostFunc,
	},
}

WasmFunc :: struct {
	instance:     ^ModuleInstance,
	locals_count: int,
	code:         []VM_Instruction,
}

HostFuncProc :: #type proc(instance: ^ModuleInstance, args: []u64) -> []u64

HostFunc :: struct {
	proc_ptr: HostFuncProc,
}

TableInstance :: struct {
	elem_type: u8,
	limits:    Limits,
	elems:     []u32, // store indices of functions, 0xFFFFFFFF for null
}

MemoryInstance :: struct {
	limits: Limits,
	data:   [dynamic]u8,
}

GlobalInstance :: struct {
	type:  GlobalType,
	value: u64, // raw bits representing i32, i64, f32, f64
}

// Helper to grow a memory instance by N pages (64KB each)
grow_memory :: proc(mem: ^MemoryInstance, pages: int) -> int {
	old_size_bytes := len(mem.data)
	old_pages := old_size_bytes / PAGE_SIZE
	
	new_pages := old_pages + pages
	if mem.limits.has_max && new_pages > int(mem.limits.max) {
		return -1
	}
	
	// Max limit of WASM memory is 65536 pages (4GB)
	if new_pages > 65536 {
		return -1
	}

	new_size_bytes := new_pages * PAGE_SIZE
	resize(&mem.data, new_size_bytes)
	
	// Zero out newly allocated space
	for i in old_size_bytes ..< new_size_bytes {
		mem.data[i] = 0
	}
	
	return old_pages
}
