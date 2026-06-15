package wasm

import "core:fmt"
import "core:slice"

InstantiateError :: enum {
	None,
	Missing_Import,
	Import_Kind_Mismatch,
	Import_Signature_Mismatch,
	Element_Offset_Out_Of_Bounds,
	Data_Offset_Out_Of_Bounds,
	Compilation_Failed,
}

ImportInstance :: struct {
	module: string,
	name:   string,
	kind:   ImportKind,
	index:  u32, // index into store respective array
}

evaluate_init_expr :: proc(store: ^Store, instance: ^ModuleInstance, expr: []u8) -> u64 {
	r := Reader{data = expr, pos = 0}
	op_byte, ok := read_u8(&r)
	if !ok do return 0
	op := Opcode(op_byte)
	
	#partial switch op {
	case .I32Const:
		val, _ := read_varint(&r, i32)
		return u64(u32(val))
	case .I64Const:
		val, _ := read_varint(&r, i64)
		return u64(val)
	case .F32Const:
		val_bytes, _ := read_bytes(&r, 4)
		f32_val := slice.reinterpret([]f32, val_bytes)[0]
		return u64(transmute(u32)f32_val)
	case .F64Const:
		val_bytes, _ := read_bytes(&r, 8)
		f64_val := slice.reinterpret([]f64, val_bytes)[0]
		return transmute(u64)f64_val
	case .GlobalGet:
		idx, _ := read_varuint(&r, u32)
		store_idx := instance.global_indices[idx]
		return store.globals[store_idx].value
	case:
		panic("Unsupported initializer expression opcode")
	}
}

instantiate_module :: proc(store: ^Store, mod: ^Module, imports: []ImportInstance) -> (instance: ^ModuleInstance, err: InstantiateError) {
	inst := new(ModuleInstance)
	inst.types = mod.types
	
	// Pre-size indices lists
	func_indices := make([dynamic]u32)
	table_indices := make([dynamic]u32)
	mem_indices := make([dynamic]u32)
	global_indices := make([dynamic]u32)
	inst.exports = make(map[string]ExportInstance)

	// 1. Resolve imports
	for imp in mod.imports {
		found := false
		resolved_idx: u32 = 0
		for ext in imports {
			if ext.module == imp.module && ext.name == imp.name {
				if ext.kind != imp.kind {
					return nil, .Import_Kind_Mismatch
				}
				resolved_idx = ext.index
				found = true
				break
			}
		}

		if !found {
			fmt.printf("Missing import: %s.%s\n", imp.module, imp.name)
			return nil, .Missing_Import
		}

		switch imp.kind {
		case .Func:
			// Verify signature matches
			imp_func := &store.funcs[resolved_idx]
			expected_type := mod.types[imp.desc.(TypeIdx)]
			if !signatures_match(imp_func.type, expected_type) {
				return nil, .Import_Signature_Mismatch
			}
			append(&func_indices, resolved_idx)
		case .Table:
			append(&table_indices, resolved_idx)
		case .Mem:
			append(&mem_indices, resolved_idx)
		case .Global:
			append(&global_indices, resolved_idx)
		}
	}

	// 2. Allocate Tables
	for tab in mod.tables {
		store_idx := u32(len(store.tables))
		elems := make([]u32, tab.limits.min)
		for i in 0 ..< tab.limits.min {
			elems[i] = 0xFFFFFFFF
		}
		append(&store.tables, TableInstance{
			elem_type = tab.elem_type,
			limits = tab.limits,
			elems = elems,
		})
		append(&table_indices, store_idx)
	}

	// 3. Allocate Memories
	for mem in mod.memories {
		store_idx := u32(len(store.memories))
		data := make([dynamic]u8, mem.limits.min * PAGE_SIZE)
		for i in 0 ..< len(data) {
			data[i] = 0
		}
		append(&store.memories, MemoryInstance{
			limits = mem.limits,
			data = data,
		})
		append(&mem_indices, store_idx)
	}

	// 4. Allocate Globals
	inst.global_indices = global_indices[:]
	for glob in mod.globals {
		store_idx := u32(len(store.globals))
		val := evaluate_init_expr(store, inst, glob.init_expr)
		append(&store.globals, GlobalInstance{
			type = glob.type,
			value = val,
		})
		append(&global_indices, store_idx)
	}
	inst.global_indices = global_indices[:] // update slice

	// 5. Compile & Allocate Functions
	// We need to associate compiled functions with their types
	for i in 0 ..< len(mod.codes) {
		code_body := mod.codes[i]
		t_idx := mod.functions[i]
		sig := mod.types[t_idx]
		
		compiled_code, locals_count, ok := compile_function(mod, sig, code_body.locals, code_body.body)
		if !ok {
			return nil, .Compilation_Failed
		}
		
		store_idx := u32(len(store.funcs))
		append(&store.funcs, FunctionInstance{
			type = sig,
			kind = WasmFunc{
				instance = inst,
				locals_count = locals_count,
				code = compiled_code,
			},
		})
		append(&func_indices, store_idx)
	}
	
	inst.func_indices = func_indices[:]
	inst.table_indices = table_indices[:]
	inst.mem_indices = mem_indices[:]

	// 6. Initialize Elements
	for el in mod.elements {
		store_tab_idx := table_indices[el.table_idx]
		tab_inst := &store.tables[store_tab_idx]
		
		offset := evaluate_init_expr(store, inst, el.offset_expr)
		if int(offset) + len(el.init_funcs) > len(tab_inst.elems) {
			return nil, .Element_Offset_Out_Of_Bounds
		}
		
		for i in 0 ..< len(el.init_funcs) {
			mod_func_idx := el.init_funcs[i]
			store_func_idx := func_indices[mod_func_idx]
			tab_inst.elems[int(offset) + i] = store_func_idx
		}
	}

	// 7. Initialize Data
	for dat in mod.datas {
		store_mem_idx := mem_indices[dat.mem_idx]
		mem_inst := &store.memories[store_mem_idx]
		
		offset := evaluate_init_expr(store, inst, dat.offset_expr)
		if int(offset) + len(dat.init_bytes) > len(mem_inst.data) {
			return nil, .Data_Offset_Out_Of_Bounds
		}
		
		for i in 0 ..< len(dat.init_bytes) {
			mem_inst.data[int(offset) + i] = dat.init_bytes[i]
		}
	}

	// 8. Populate Exports
	for exp in mod.exports {
		store_idx: u32 = 0
		switch exp.desc.kind {
		case .Func:
			store_idx = func_indices[exp.desc.index]
		case .Table:
			store_idx = table_indices[exp.desc.index]
		case .Mem:
			store_idx = mem_indices[exp.desc.index]
		case .Global:
			store_idx = global_indices[exp.desc.index]
		}
		inst.exports[exp.name] = ExportInstance{
			kind = exp.desc.kind,
			index = store_idx,
		}
	}

	return inst, .None
}
