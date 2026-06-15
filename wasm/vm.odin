package wasm

import "core:fmt"
import "core:math"
import "core:math/bits"
import "core:slice"

VM_Frame :: struct {
	instance:     ^ModuleInstance,
	code:         []VM_Instruction,
	ip:           int,
	fp:           int,
	locals_count: int,
	result_count: int,
	ret_ip:       int,
	ret_code:     []VM_Instruction,
}

VM_State :: struct {
	store:  ^Store,
	stack:  []u64,
	sp:     int,
	frames: []VM_Frame,
	fp:     int,
}

init_vm :: proc(store: ^Store) -> VM_State {
	return VM_State{
		store = store,
		stack = make([]u64, 65536),
		sp = 0,
		frames = make([]VM_Frame, 1024),
		fp = -1,
	}
}

free_vm :: proc(vm: ^VM_State) {
	delete(vm.stack)
	delete(vm.frames)
}

to_f32 :: #force_inline proc(val: u64) -> f32 {
	return transmute(f32)u32(val)
}

from_f32 :: #force_inline proc(val: f32) -> u64 {
	return u64(transmute(u32)val)
}

to_f64 :: #force_inline proc(val: u64) -> f64 {
	return transmute(f64)val
}

from_f64 :: #force_inline proc(val: f64) -> u64 {
	return transmute(u64)val
}

signatures_match :: proc(a, b: FuncType) -> bool {
	if len(a.params) != len(b.params) || len(a.results) != len(b.results) {
		return false
	}
	for i in 0 ..< len(a.params) {
		if a.params[i] != b.params[i] do return false
	}
	for i in 0 ..< len(a.results) {
		if a.results[i] != b.results[i] do return false
	}
	return true
}

check_mem_bounds :: #force_inline proc(mem: ^MemoryInstance, addr: u32, size: u32) -> bool {
	return int(addr) + int(size) <= len(mem.data)
}

execute_wasm :: proc(vm: ^VM_State, func_inst_idx: u32, args: []u64) -> []u64 {
	// Push arguments to stack
	for val in args {
		vm.stack[vm.sp] = val
		vm.sp += 1
	}

	func_inst := &vm.store.funcs[func_inst_idx]
	param_count := len(func_inst.type.params)
	result_count := len(func_inst.type.results)

	switch kind in func_inst.kind {
	case HostFunc:
		res := kind.proc_ptr(nil, args)
		return res
	case WasmFunc:
		vm.fp = 0
		cur_frame := &vm.frames[vm.fp]
		cur_frame.instance = kind.instance
		cur_frame.code = kind.code
		cur_frame.ip = 0
		cur_frame.fp = vm.sp - param_count
		cur_frame.locals_count = kind.locals_count
		cur_frame.result_count = result_count

		// Initialize locals to 0
		for i in param_count ..< kind.locals_count {
			vm.stack[cur_frame.fp + i] = 0
		}
		vm.sp = cur_frame.fp + kind.locals_count

		code := cur_frame.code
		ip := 0
		fp := cur_frame.fp
		locals_count := cur_frame.locals_count

		for {
			inst := &code[ip]
			
			switch inst.op {
			case .Unreachable:
				panic("WASM trap: unreachable instruction executed")

			case .Nop:
				ip += 1

			case .Jmp:
				target := int(inst.arg0)
				drop := u32(inst.arg1 & 0xFFFFFFFF)
				keep := u32((inst.arg1 >> 32) & 0xFFFFFFFF)
				if drop > 0 {
					for i in 0 ..< keep {
						vm.stack[vm.sp - int(keep) - int(drop) + int(i)] = vm.stack[vm.sp - int(keep) + int(i)]
					}
					vm.sp -= int(drop)
				}
				ip = target

			case .JmpIf:
				cond := i32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				if cond != 0 {
					target := int(inst.arg0)
					drop := u32(inst.arg1 & 0xFFFFFFFF)
					keep := u32((inst.arg1 >> 32) & 0xFFFFFFFF)
					if drop > 0 {
						for i in 0 ..< keep {
							vm.stack[vm.sp - int(keep) - int(drop) + int(i)] = vm.stack[vm.sp - int(keep) + int(i)]
						}
						vm.sp -= int(drop)
					}
					ip = target
				} else {
					ip += 1
				}

			case .JmpIfFalse:
				cond := i32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				if cond == 0 {
					ip = int(inst.arg0)
				} else {
					ip += 1
				}

			case .JmpTable:
				idx := i32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				
				count := int(inst.arg1)
				table_ptr := (^Branch_Target)(uintptr(inst.arg0))
				table := slice.from_ptr(table_ptr, count + 1)
				
				bt: Branch_Target
				if idx >= 0 && idx < i32(count) {
					bt = table[idx]
				} else {
					bt = table[count]
				}
				
				if bt.drop > 0 {
					for i in 0 ..< bt.keep {
						vm.stack[vm.sp - int(bt.keep) - int(bt.drop) + int(i)] = vm.stack[vm.sp - int(bt.keep) + int(i)]
					}
					vm.sp -= int(bt.drop)
				}
				ip = int(bt.target_ip)

			case .Call:
				func_idx := u32(inst.arg0)
				store_func_idx := cur_frame.instance.func_indices[func_idx]
				next_func := &vm.store.funcs[store_func_idx]
				
				p_cnt := len(next_func.type.params)
				r_cnt := len(next_func.type.results)
				
				switch k in next_func.kind {
				case HostFunc:
					args_slice := vm.stack[vm.sp - p_cnt : vm.sp]
					res := k.proc_ptr(cur_frame.instance, args_slice)
					vm.sp -= p_cnt
					for val in res {
						vm.stack[vm.sp] = val
						vm.sp += 1
					}
					ip += 1
				case WasmFunc:
					cur_frame.ip = ip + 1
					
					vm.fp += 1
					new_frame := &vm.frames[vm.fp]
					new_frame.instance = k.instance
					new_frame.code = k.code
					new_frame.ip = 0
					new_frame.fp = vm.sp - p_cnt
					new_frame.locals_count = k.locals_count
					new_frame.result_count = r_cnt
					
					for i in p_cnt ..< k.locals_count {
						vm.stack[new_frame.fp + i] = 0
					}
					vm.sp = new_frame.fp + k.locals_count
					
					cur_frame = new_frame
					code = cur_frame.code
					ip = 0
					fp = cur_frame.fp
					locals_count = cur_frame.locals_count
				}

			case .CallIndirect:
				table_idx := u32(inst.arg0)
				type_idx := u32(inst.arg1)
				
				elem_idx := i32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				
				store_table_idx := cur_frame.instance.table_indices[table_idx]
				table_inst := &vm.store.tables[store_table_idx]
				
				if elem_idx < 0 || elem_idx >= i32(len(table_inst.elems)) {
					panic("WASM trap: table index out of bounds")
				}
				
				store_func_idx := table_inst.elems[elem_idx]
				if store_func_idx == 0xFFFFFFFF {
					panic("WASM trap: uninitialized table element")
				}
				
				next_func := &vm.store.funcs[store_func_idx]
				expected_type := cur_frame.instance.types[type_idx]
				if !signatures_match(expected_type, next_func.type) {
					panic("WASM trap: indirect call signature mismatch")
				}
				
				p_cnt := len(next_func.type.params)
				r_cnt := len(next_func.type.results)
				
				switch k in next_func.kind {
				case HostFunc:
					args_slice := vm.stack[vm.sp - p_cnt : vm.sp]
					res := k.proc_ptr(cur_frame.instance, args_slice)
					vm.sp -= p_cnt
					for val in res {
						vm.stack[vm.sp] = val
						vm.sp += 1
					}
					ip += 1
				case WasmFunc:
					cur_frame.ip = ip + 1
					
					vm.fp += 1
					new_frame := &vm.frames[vm.fp]
					new_frame.instance = k.instance
					new_frame.code = k.code
					new_frame.ip = 0
					new_frame.fp = vm.sp - p_cnt
					new_frame.locals_count = k.locals_count
					new_frame.result_count = r_cnt
					
					for i in p_cnt ..< k.locals_count {
						vm.stack[new_frame.fp + i] = 0
					}
					vm.sp = new_frame.fp + k.locals_count
					
					cur_frame = new_frame
					code = cur_frame.code
					ip = 0
					fp = cur_frame.fp
					locals_count = cur_frame.locals_count
				}

			case .LocalGet:
				idx := int(inst.arg0)
				vm.stack[vm.sp] = vm.stack[fp + idx]
				vm.sp += 1
				ip += 1

			case .LocalSet:
				idx := int(inst.arg0)
				vm.stack[fp + idx] = vm.stack[vm.sp - 1]
				vm.sp -= 1
				ip += 1

			case .LocalTee:
				idx := int(inst.arg0)
				vm.stack[fp + idx] = vm.stack[vm.sp - 1]
				ip += 1

			case .GlobalGet:
				idx := u32(inst.arg0)
				store_global_idx := cur_frame.instance.global_indices[idx]
				vm.stack[vm.sp] = vm.store.globals[store_global_idx].value
				vm.sp += 1
				ip += 1

			case .GlobalSet:
				idx := u32(inst.arg0)
				store_global_idx := cur_frame.instance.global_indices[idx]
				vm.store.globals[store_global_idx].value = vm.stack[vm.sp - 1]
				vm.sp -= 1
				ip += 1

			case .I32Load:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u32)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I64Load:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 8) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = (^u64)(raw_data(mem.data[addr:]))^
				vm.sp += 1
				ip += 1

			case .F32Load:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u32)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .F64Load:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 8) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = (^u64)(raw_data(mem.data[addr:]))^
				vm.sp += 1
				ip += 1

			case .I32Load8_S:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64(i64((^i8)(raw_data(mem.data[addr:]))^))
				vm.sp += 1
				ip += 1

			case .I32Load8_U:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u8)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I32Load16_S:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64(i64((^i16)(raw_data(mem.data[addr:]))^))
				vm.sp += 1
				ip += 1

			case .I32Load16_U:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u16)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I64Load8_S:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64(i64((^i8)(raw_data(mem.data[addr:]))^))
				vm.sp += 1
				ip += 1

			case .I64Load8_U:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u8)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I64Load16_S:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64(i64((^i16)(raw_data(mem.data[addr:]))^))
				vm.sp += 1
				ip += 1

			case .I64Load16_U:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u16)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I64Load32_S:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64(i64((^i32)(raw_data(mem.data[addr:]))^))
				vm.sp += 1
				ip += 1

			case .I64Load32_U:
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 1])
				vm.sp -= 1
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				vm.stack[vm.sp] = u64((^u32)(raw_data(mem.data[addr:]))^)
				vm.sp += 1
				ip += 1

			case .I32Store:
				val := u32(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				((^u32)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I64Store:
				val := vm.stack[vm.sp - 1]
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 8) do panic("WASM trap: out of bounds memory access")
				((^u64)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .F32Store:
				val := u32(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				((^u32)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .F64Store:
				val := vm.stack[vm.sp - 1]
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 8) do panic("WASM trap: out of bounds memory access")
				((^u64)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I32Store8:
				val := u8(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				((^u8)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I32Store16:
				val := u16(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				((^u16)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I64Store8:
				val := u8(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 1) do panic("WASM trap: out of bounds memory access")
				((^u8)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I64Store16:
				val := u16(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 2) do panic("WASM trap: out of bounds memory access")
				((^u16)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .I64Store32:
				val := u32(vm.stack[vm.sp - 1])
				offset := u32(inst.arg1)
				base := u32(vm.stack[vm.sp - 2])
				vm.sp -= 2
				addr := base + offset
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				if !check_mem_bounds(mem, addr, 4) do panic("WASM trap: out of bounds memory access")
				((^u32)(raw_data(mem.data[addr:]))^) = val
				ip += 1

			case .MemorySize:
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				vm.stack[vm.sp] = u64(len(mem.data) / PAGE_SIZE)
				vm.sp += 1
				ip += 1

			case .MemoryGrow:
				delta := i32(vm.stack[vm.sp - 1])
				mem := &vm.store.memories[cur_frame.instance.mem_indices[0]]
				old_pages := grow_memory(mem, int(delta))
				vm.stack[vm.sp - 1] = u64(i64(old_pages))
				ip += 1

			case .Const32:
				vm.stack[vm.sp] = u64(inst.arg0)
				vm.sp += 1
				ip += 1

			case .Const64:
				vm.stack[vm.sp] = u64(inst.arg0)
				vm.sp += 1
				ip += 1

			case .I32Eqz:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(1 if val == 0 else 0)
				ip += 1

			case .I32Eq:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a == b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Ne:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a != b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Lt_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Lt_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Gt_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Gt_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Le_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Le_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Ge_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Ge_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Eqz:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = u64(1 if val == 0 else 0)
				ip += 1

			case .I64Eq:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a == b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Ne:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a != b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Lt_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Lt_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Gt_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Gt_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Le_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Le_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Ge_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .I64Ge_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Eq:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a == b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Ne:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a != b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Lt:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Gt:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Le:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .F32Ge:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Eq:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a == b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Ne:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a != b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Lt:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a < b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Gt:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a > b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Le:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a <= b else 0)
				vm.sp -= 1
				ip += 1

			case .F64Ge:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(1 if a >= b else 0)
				vm.sp -= 1
				ip += 1

			case .I32Clz:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(bits.count_leading_zeros(val))
				ip += 1

			case .I32Ctz:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(bits.count_trailing_zeros(val))
				ip += 1

			case .I32Popcnt:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(bits.count_ones(val))
				ip += 1

			case .I32Add:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a + b)
				vm.sp -= 1
				ip += 1

			case .I32Sub:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a - b)
				vm.sp -= 1
				ip += 1

			case .I32Mul:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a * b)
				vm.sp -= 1
				ip += 1

			case .I32Div_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				if a == min(i32) && b == -1 do panic("WASM trap: integer overflow")
				vm.stack[vm.sp - 2] = u64(u32(a / b))
				vm.sp -= 1
				ip += 1

			case .I32Div_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				vm.stack[vm.sp - 2] = u64(a / b)
				vm.sp -= 1
				ip += 1

			case .I32Rem_S:
				a := i32(vm.stack[vm.sp - 2])
				b := i32(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				// Overflow check for remainder is not trapping in Wasm, but we safe guard it
				if a == min(i32) && b == -1 {
					vm.stack[vm.sp - 2] = 0
				} else {
					vm.stack[vm.sp - 2] = u64(u32(a % b))
				}
				vm.sp -= 1
				ip += 1

			case .I32Rem_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				vm.stack[vm.sp - 2] = u64(a % b)
				vm.sp -= 1
				ip += 1

			case .I32And:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a & b)
				vm.sp -= 1
				ip += 1

			case .I32Or:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a | b)
				vm.sp -= 1
				ip += 1

			case .I32Xor:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a ~ b)
				vm.sp -= 1
				ip += 1

			case .I32Shl:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a << (b & 31))
				vm.sp -= 1
				ip += 1

			case .I32Shr_S:
				a := i32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(u32(a >> (b & 31)))
				vm.sp -= 1
				ip += 1

			case .I32Shr_U:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(a >> (b & 31))
				vm.sp -= 1
				ip += 1

			case .I32Rotl:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(bits.rotate_left32(a, int(b)))
				vm.sp -= 1
				ip += 1

			case .I32Rotr:
				a := u32(vm.stack[vm.sp - 2])
				b := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = u64(bits.rotate_left32(a, -int(b)))
				vm.sp -= 1
				ip += 1

			case .I64Clz:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = u64(bits.count_leading_zeros(val))
				ip += 1

			case .I64Ctz:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = u64(bits.count_trailing_zeros(val))
				ip += 1

			case .I64Popcnt:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = u64(bits.count_ones(val))
				ip += 1

			case .I64Add:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a + b
				vm.sp -= 1
				ip += 1

			case .I64Sub:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a - b
				vm.sp -= 1
				ip += 1

			case .I64Mul:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a * b
				vm.sp -= 1
				ip += 1

			case .I64Div_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				if a == min(i64) && b == -1 do panic("WASM trap: integer overflow")
				vm.stack[vm.sp - 2] = u64(a / b)
				vm.sp -= 1
				ip += 1

			case .I64Div_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				if b == 0 do panic("WASM trap: integer divide by zero")
				vm.stack[vm.sp - 2] = a / b
				vm.sp -= 1
				ip += 1

			case .I64Rem_S:
				a := i64(vm.stack[vm.sp - 2])
				b := i64(vm.stack[vm.sp - 1])
				if b == 0 do panic("WASM trap: integer divide by zero")
				if a == min(i64) && b == -1 {
					vm.stack[vm.sp - 2] = 0
				} else {
					vm.stack[vm.sp - 2] = u64(a % b)
				}
				vm.sp -= 1
				ip += 1

			case .I64Rem_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				if b == 0 do panic("WASM trap: integer divide by zero")
				vm.stack[vm.sp - 2] = a % b
				vm.sp -= 1
				ip += 1

			case .I64And:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a & b
				vm.sp -= 1
				ip += 1

			case .I64Or:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a | b
				vm.sp -= 1
				ip += 1

			case .I64Xor:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a ~ b
				vm.sp -= 1
				ip += 1

			case .I64Shl:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a << (b & 63)
				vm.sp -= 1
				ip += 1

			case .I64Shr_S:
				a := i64(vm.stack[vm.sp - 2])
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = u64(a >> (b & 63))
				vm.sp -= 1
				ip += 1

			case .I64Shr_U:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = a >> (b & 63)
				vm.sp -= 1
				ip += 1

			case .I64Rotl:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = bits.rotate_left64(a, int(b))
				vm.sp -= 1
				ip += 1

			case .I64Rotr:
				a := vm.stack[vm.sp - 2]
				b := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 2] = bits.rotate_left64(a, -int(b))
				vm.sp -= 1
				ip += 1

			case .F32Abs:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.abs(val))
				ip += 1

			case .F32Neg:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(-val)
				ip += 1

			case .F32Ceil:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.ceil(val))
				ip += 1

			case .F32Floor:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.floor(val))
				ip += 1

			case .F32Trunc:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.trunc(val))
				ip += 1

			case .F32Nearest:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.round(val))
				ip += 1

			case .F32Sqrt:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(math.sqrt(val))
				ip += 1

			case .F32Add:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(a + b)
				vm.sp -= 1
				ip += 1

			case .F32Sub:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(a - b)
				vm.sp -= 1
				ip += 1

			case .F32Mul:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(a * b)
				vm.sp -= 1
				ip += 1

			case .F32Div:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(a / b)
				vm.sp -= 1
				ip += 1

			case .F32Min:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(math.min(a, b))
				vm.sp -= 1
				ip += 1

			case .F32Max:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(math.max(a, b))
				vm.sp -= 1
				ip += 1

			case .F32Copysign:
				a := to_f32(vm.stack[vm.sp - 2])
				b := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f32(math.copy_sign(a, b))
				vm.sp -= 1
				ip += 1

			case .F64Abs:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.abs(val))
				ip += 1

			case .F64Neg:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(-val)
				ip += 1

			case .F64Ceil:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.ceil(val))
				ip += 1

			case .F64Floor:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.floor(val))
				ip += 1

			case .F64Trunc:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.trunc(val))
				ip += 1

			case .F64Nearest:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.round(val))
				ip += 1

			case .F64Sqrt:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(math.sqrt(val))
				ip += 1

			case .F64Add:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(a + b)
				vm.sp -= 1
				ip += 1

			case .F64Sub:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(a - b)
				vm.sp -= 1
				ip += 1

			case .F64Mul:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(a * b)
				vm.sp -= 1
				ip += 1

			case .F64Div:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(a / b)
				vm.sp -= 1
				ip += 1

			case .F64Min:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(math.min(a, b))
				vm.sp -= 1
				ip += 1

			case .F64Max:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(math.max(a, b))
				vm.sp -= 1
				ip += 1

			case .F64Copysign:
				a := to_f64(vm.stack[vm.sp - 2])
				b := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 2] = from_f64(math.copy_sign(a, b))
				vm.sp -= 1
				ip += 1

			case .I32WrapI64:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = u64(u32(val))
				ip += 1

			case .I32TruncF32S:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(u32(i32(val)))
				ip += 1

			case .I32TruncF32U:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(u32(val))
				ip += 1

			case .I32TruncF64S:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(u32(i32(val)))
				ip += 1

			case .I32TruncF64U:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(u32(val))
				ip += 1

			case .I64ExtendI32S:
				val := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(i64(val))
				ip += 1

			case .I64ExtendI32U:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(val)
				ip += 1

			case .I64TruncF32S:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(i64(val))
				ip += 1

			case .I64TruncF32U:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(val)
				ip += 1

			case .I64TruncF64S:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(i64(val))
				ip += 1

			case .I64TruncF64U:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = u64(val)
				ip += 1

			case .F32ConvertI32S:
				val := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(f32(val))
				ip += 1

			case .F32ConvertI32U:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(f32(val))
				ip += 1

			case .F32ConvertI64S:
				val := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(f32(val))
				ip += 1

			case .F32ConvertI64U:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = from_f32(f32(val))
				ip += 1

			case .F32DemoteF64:
				val := to_f64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f32(f32(val))
				ip += 1

			case .F64ConvertI32S:
				val := i32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(f64(val))
				ip += 1

			case .F64ConvertI32U:
				val := u32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(f64(val))
				ip += 1

			case .F64ConvertI64S:
				val := i64(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(f64(val))
				ip += 1

			case .F64ConvertI64U:
				val := vm.stack[vm.sp - 1]
				vm.stack[vm.sp - 1] = from_f64(f64(val))
				ip += 1

			case .F64PromoteF32:
				val := to_f32(vm.stack[vm.sp - 1])
				vm.stack[vm.sp - 1] = from_f64(f64(val))
				ip += 1

			case .I32ReinterpretF32, .I64ReinterpretF64, .F32ReinterpretI32, .F64ReinterpretI64:
				// Reinterpret is zero-cost bit preservation
				ip += 1

			case .Select:
				cond := i32(vm.stack[vm.sp - 1])
				val2 := vm.stack[vm.sp - 2]
				val1 := vm.stack[vm.sp - 3]
				vm.stack[vm.sp - 3] = val1 if cond != 0 else val2
				vm.sp -= 2
				ip += 1

			case .EndFunc:
				if vm.fp == 0 {
					vm.fp = -1
					break
				}
				
				res_cnt := cur_frame.result_count
				res_sp := vm.sp
				caller_fp := cur_frame.fp
				
				for i in 0 ..< res_cnt {
					vm.stack[caller_fp + i] = vm.stack[res_sp - res_cnt + i]
				}
				vm.sp = caller_fp + res_cnt
				
				// Pop frame
				vm.fp -= 1
				cur_frame = &vm.frames[vm.fp]
				code = cur_frame.code
				ip = cur_frame.ip
				fp = cur_frame.fp
				locals_count = cur_frame.locals_count
			}

			if vm.fp == -1 {
				break
			}
		}

		res_slice := make([]u64, result_count)
		for i in 0 ..< result_count {
			res_slice[i] = vm.stack[vm.sp - result_count + i]
		}
		vm.sp -= result_count
		return res_slice
	}

	return nil
}
