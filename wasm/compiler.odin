package wasm

import "core:fmt"
import "core:slice"

VM_Opcode :: enum u16 {
	Unreachable,
	Nop,
	Jmp,
	JmpIf,
	JmpIfFalse,
	JmpTable,
	Call,
	CallIndirect,
	Select,
	LocalGet,
	LocalSet,
	LocalTee,
	GlobalGet,
	GlobalSet,
	I32Load,
	I64Load,
	F32Load,
	F64Load,
	I32Load8_S,
	I32Load8_U,
	I32Load16_S,
	I32Load16_U,
	I64Load8_S,
	I64Load8_U,
	I64Load16_S,
	I64Load16_U,
	I64Load32_S,
	I64Load32_U,
	I32Store,
	I64Store,
	F32Store,
	F64Store,
	I32Store8,
	I32Store16,
	I64Store8,
	I64Store16,
	I64Store32,
	MemorySize,
	MemoryGrow,
	Const32,
	Const64,
	I32Eqz,
	I32Eq,
	I32Ne,
	I32Lt_S,
	I32Lt_U,
	I32Gt_S,
	I32Gt_U,
	I32Le_S,
	I32Le_U,
	I32Ge_S,
	I32Ge_U,
	I64Eqz,
	I64Eq,
	I64Ne,
	I64Lt_S,
	I64Lt_U,
	I64Gt_S,
	I64Gt_U,
	I64Le_S,
	I64Le_U,
	I64Ge_S,
	I64Ge_U,
	F32Eq,
	F32Ne,
	F32Lt,
	F32Gt,
	F32Le,
	F32Ge,
	F64Eq,
	F64Ne,
	F64Lt,
	F64Gt,
	F64Le,
	F64Ge,
	I32Clz,
	I32Ctz,
	I32Popcnt,
	I32Add,
	I32Sub,
	I32Mul,
	I32Div_S,
	I32Div_U,
	I32Rem_S,
	I32Rem_U,
	I32And,
	I32Or,
	I32Xor,
	I32Shl,
	I32Shr_S,
	I32Shr_U,
	I32Rotl,
	I32Rotr,
	I64Clz,
	I64Ctz,
	I64Popcnt,
	I64Add,
	I64Sub,
	I64Mul,
	I64Div_S,
	I64Div_U,
	I64Rem_S,
	I64Rem_U,
	I64And,
	I64Or,
	I64Xor,
	I64Shl,
	I64Shr_S,
	I64Shr_U,
	I64Rotl,
	I64Rotr,
	F32Abs,
	F32Neg,
	F32Ceil,
	F32Floor,
	F32Trunc,
	F32Nearest,
	F32Sqrt,
	F32Add,
	F32Sub,
	F32Mul,
	F32Div,
	F32Min,
	F32Max,
	F32Copysign,
	F64Abs,
	F64Neg,
	F64Ceil,
	F64Floor,
	F64Trunc,
	F64Nearest,
	F64Sqrt,
	F64Add,
	F64Sub,
	F64Mul,
	F64Div,
	F64Min,
	F64Max,
	F64Copysign,
	I32WrapI64,
	I32TruncF32S,
	I32TruncF32U,
	I32TruncF64S,
	I32TruncF64U,
	I64ExtendI32S,
	I64ExtendI32U,
	I64TruncF32S,
	I64TruncF32U,
	I64TruncF64S,
	I64TruncF64U,
	F32ConvertI32S,
	F32ConvertI32U,
	F32ConvertI64S,
	F32ConvertI64U,
	F32DemoteF64,
	F64ConvertI32S,
	F64ConvertI32U,
	F64ConvertI64S,
	F64ConvertI64U,
	F64PromoteF32,
	I32ReinterpretF32,
	I64ReinterpretF64,
	F32ReinterpretI32,
	F64ReinterpretI64,
	EndFunc,
}

VM_Instruction :: struct {
	op:   VM_Opcode,
	arg0: i64,
	arg1: i64,
}

Branch_Target :: struct {
	target_ip: i64,
	keep:      i64,
	drop:      i64,
}

Pending_Jump :: union {
	int, // instruction index of direct Jmp/JmpIf
	^Branch_Target, // pointer to table element of JmpTable
}

Control_Block :: struct {
	kind:          Block_Kind,
	start_ip:      int,
	expected_sp:   int, // relative to frame base + locals
	param_count:   int,
	result_count:  int,
	pending_jumps: [dynamic]Pending_Jump,
	else_jmp_idx:  int,
	has_else:      bool,
}

Compiler :: struct {
	mod:           ^Module,
	code:          [dynamic]VM_Instruction,
	control_stack: [dynamic]Control_Block,
	virtual_sp:    int,
}

get_func_type_from_mod :: proc(mod: ^Module, func_idx: u32) -> FuncType {
	import_func_cnt := 0
	for imp in mod.imports {
		if imp.kind == .Func {
			import_func_cnt += 1
		}
	}

	if func_idx < u32(import_func_cnt) {
		cur_idx := 0
		for imp in mod.imports {
			if imp.kind == .Func {
				if cur_idx == int(func_idx) {
					t_idx := imp.desc.(TypeIdx)
					return mod.types[t_idx]
				}
				cur_idx += 1
			}
		}
	} else {
		internal_idx := func_idx - u32(import_func_cnt)
		t_idx := mod.functions[internal_idx]
		return mod.types[t_idx]
	}

	panic("Invalid function index")
}

resolve_block_type :: proc(types: []FuncType, val: i64) -> (param_count: int, result_count: int) {
	if val == -0x40 {
		return 0, 0
	}
	if val == -1 || val == -2 || val == -3 || val == -4 {
		return 0, 1
	}
	// It's a type index
	if val >= 0 && val < i64(len(types)) {
		sig := types[val]
		return len(sig.params), len(sig.results)
	}
	return 0, 0
}

get_branch_target :: proc(c: ^Compiler, label_depth: u32) -> Branch_Target {
	target_depth := int(label_depth)
	target_cb := &c.control_stack[len(c.control_stack) - 1 - target_depth]
	keep := target_cb.result_count
	if target_cb.kind == .Loop {
		keep = target_cb.param_count
	}
	target_expected_sp := target_cb.expected_sp
	current_sp := c.virtual_sp
	drop := current_sp - target_expected_sp - keep
	if drop < 0 {
		drop = 0
	}

	target_ip := i64(0)
	if target_cb.kind == .Loop {
		target_ip = i64(target_cb.start_ip)
	}

	return Branch_Target{target_ip = target_ip, keep = i64(keep), drop = i64(drop)}
}

compile_function :: proc(
	mod: ^Module,
	func_type: FuncType,
	locals: []Locals,
	body: []u8,
) -> (
	code: []VM_Instruction,
	locals_count: int,
	ok: bool,
) {
	param_count := len(func_type.params)
	local_count := 0
	for l in locals {
		local_count += int(l.count)
	}
	tot_locals_count := param_count + local_count

	c := Compiler {
		mod           = mod,
		code          = make([dynamic]VM_Instruction),
		control_stack = make([dynamic]Control_Block),
		virtual_sp    = 0,
	}

	// Push implicit outermost block for return
	append(
		&c.control_stack,
		Control_Block {
			kind = .Block,
			start_ip = 0,
			expected_sp = 0,
			param_count = 0,
			result_count = len(func_type.results),
			pending_jumps = make([dynamic]Pending_Jump),
			else_jmp_idx = -1,
		},
	)

	r := Reader {
		data = body,
		pos  = 0,
	}

	for r.pos < len(r.data) {
		op_byte := r.data[r.pos]
		r.pos += 1
		op := Opcode(op_byte)

		#partial switch op {
		case .Unreachable:
			append(&c.code, VM_Instruction{op = .Unreachable})

		case .Nop:
			append(&c.code, VM_Instruction{op = .Nop})

		case .Block:
			block_type_val, _ := read_varint(&r, i64)
			p_cnt, r_cnt := resolve_block_type(mod.types, block_type_val)
			c.virtual_sp -= p_cnt
			append(
				&c.control_stack,
				Control_Block {
					kind = .Block,
					start_ip = len(c.code),
					expected_sp = c.virtual_sp,
					param_count = p_cnt,
					result_count = r_cnt,
					pending_jumps = make([dynamic]Pending_Jump),
					else_jmp_idx = -1,
				},
			)
			c.virtual_sp += p_cnt

		case .Loop:
			block_type_val, _ := read_varint(&r, i64)
			p_cnt, r_cnt := resolve_block_type(mod.types, block_type_val)
			c.virtual_sp -= p_cnt
			append(
				&c.control_stack,
				Control_Block {
					kind = .Loop,
					start_ip = len(c.code),
					expected_sp = c.virtual_sp,
					param_count = p_cnt,
					result_count = r_cnt,
					pending_jumps = make([dynamic]Pending_Jump),
					else_jmp_idx = -1,
				},
			)
			c.virtual_sp += p_cnt

		case .If:
			block_type_val, _ := read_varint(&r, i64)
			p_cnt, r_cnt := resolve_block_type(mod.types, block_type_val)
			c.virtual_sp -= 1 // Condition popped
			c.virtual_sp -= p_cnt

			jmp_idx := len(c.code)
			append(&c.code, VM_Instruction{op = .JmpIfFalse, arg0 = 0})

			append(
				&c.control_stack,
				Control_Block {
					kind = .If,
					start_ip = len(c.code),
					expected_sp = c.virtual_sp,
					param_count = p_cnt,
					result_count = r_cnt,
					pending_jumps = make([dynamic]Pending_Jump),
					else_jmp_idx = jmp_idx,
				},
			)
			c.virtual_sp += p_cnt

		case .Else:
			if len(c.control_stack) == 0 {
				return nil, 0, false
			}
			cb := &c.control_stack[len(c.control_stack) - 1]
			if cb.kind != .If || cb.has_else {
				return nil, 0, false
			}

			else_end_jmp_idx := len(c.code)
			append(&c.code, VM_Instruction{op = .Jmp, arg0 = 0})

			c.code[cb.else_jmp_idx].arg0 = i64(len(c.code))
			cb.else_jmp_idx = else_end_jmp_idx
			cb.has_else = true

			c.virtual_sp = cb.expected_sp + cb.param_count

		case .End:
			if len(c.control_stack) == 0 {
				break
			}
			cb := pop(&c.control_stack)
			end_ip := len(c.code)

			if cb.kind == .Block {
				for pj in cb.pending_jumps {
					switch v in pj {
					case int:
						c.code[v].arg0 = i64(end_ip)
					case ^Branch_Target:
						v.target_ip = i64(end_ip)
					}
				}
				c.virtual_sp = cb.expected_sp + cb.result_count
			} else if cb.kind == .Loop {
				for pj in cb.pending_jumps {
					switch v in pj {
					case int:
						c.code[v].arg0 = i64(cb.start_ip)
					case ^Branch_Target:
						v.target_ip = i64(cb.start_ip)
					}
				}
				c.virtual_sp = cb.expected_sp + cb.result_count
			} else if cb.kind == .If {
				if cb.has_else {
					c.code[cb.else_jmp_idx].arg0 = i64(end_ip)
				} else {
					c.code[cb.else_jmp_idx].arg0 = i64(end_ip)
				}
				for pj in cb.pending_jumps {
					switch v in pj {
					case int:
						c.code[v].arg0 = i64(end_ip)
					case ^Branch_Target:
						v.target_ip = i64(end_ip)
					}
				}
				c.virtual_sp = cb.expected_sp + cb.result_count
			}

			delete(cb.pending_jumps)

			if len(c.control_stack) == 0 {
				append(&c.code, VM_Instruction{op = .EndFunc})
			}

		case .Br, .BrIf:
			label, _ := read_varuint(&r, u32)
			target_depth := int(label)
			if target_depth >= len(c.control_stack) {
				return nil, 0, false
			}

			target_cb := &c.control_stack[len(c.control_stack) - 1 - target_depth]
			keep := target_cb.result_count
			if target_cb.kind == .Loop {
				keep = target_cb.param_count
			}
			target_expected_sp := target_cb.expected_sp
			current_sp := c.virtual_sp
			if op == .BrIf {
				current_sp -= 1
			}

			drop := current_sp - target_expected_sp - keep
			if drop < 0 {
				drop = 0
			}

			pack_arg1 := (i64(keep) << 32) | i64(drop)
			jmp_idx := len(c.code)
			if op == .Br {
				append(&c.code, VM_Instruction{op = .Jmp, arg0 = 0, arg1 = pack_arg1})
			} else {
				append(&c.code, VM_Instruction{op = .JmpIf, arg0 = 0, arg1 = pack_arg1})
				c.virtual_sp -= 1
			}

			if target_cb.kind == .Loop {
				c.code[jmp_idx].arg0 = i64(target_cb.start_ip)
			} else {
				append(&target_cb.pending_jumps, jmp_idx)
			}

		case .BrTable:
			count, _ := read_varuint(&r, u32)
			targets := make([]u32, count)
			for i in 0 ..< count {
				targets[i], _ = read_varuint(&r, u32)
			}
			default_target, _ := read_varuint(&r, u32)

			c.virtual_sp -= 1 // pops index

			// Allocate branch target list
			table_info := make([]Branch_Target, count + 1)
			for i in 0 ..< count {
				table_info[i] = get_branch_target(&c, targets[i])
				t_cb := &c.control_stack[len(c.control_stack) - 1 - int(targets[i])]
				if t_cb.kind != .Loop {
					append(&t_cb.pending_jumps, &table_info[i])
				}
			}
			table_info[count] = get_branch_target(&c, default_target)
			t_cb := &c.control_stack[len(c.control_stack) - 1 - int(default_target)]
			if t_cb.kind != .Loop {
				append(&t_cb.pending_jumps, &table_info[count])
			}

			ptr := rawptr(raw_data(table_info))
			append(
				&c.code,
				VM_Instruction{op = .JmpTable, arg0 = i64(uintptr(ptr)), arg1 = i64(count)},
			)

		case .Return:
			outer_depth := len(c.control_stack) - 1
			target_cb := &c.control_stack[0]
			keep := target_cb.result_count
			drop := c.virtual_sp - keep
			if drop < 0 {
				drop = 0
			}
			pack_arg1 := (i64(keep) << 32) | i64(drop)

			jmp_idx := len(c.code)
			append(&c.code, VM_Instruction{op = .Jmp, arg0 = 0, arg1 = pack_arg1})
			append(&target_cb.pending_jumps, jmp_idx)

		case .Call:
			func_idx, _ := read_varuint(&r, u32)
			sig := get_func_type_from_mod(mod, func_idx)
			c.virtual_sp -= len(sig.params)
			c.virtual_sp += len(sig.results)
			append(&c.code, VM_Instruction{op = .Call, arg0 = i64(func_idx)})

		case .CallIndirect:
			type_idx, _ := read_varuint(&r, u32)
			table_idx, _ := read_u8(&r)
			sig := mod.types[type_idx]
			c.virtual_sp -= 1 // pops indirect function index
			c.virtual_sp -= len(sig.params)
			c.virtual_sp += len(sig.results)
			append(
				&c.code,
				VM_Instruction{op = .CallIndirect, arg0 = i64(table_idx), arg1 = i64(type_idx)},
			)

		case .Drop:
			c.virtual_sp -= 1

		case .Select:
			c.virtual_sp -= 3
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .Select})

		case .LocalGet:
			idx, _ := read_varuint(&r, u32)
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .LocalGet, arg0 = i64(idx)})

		case .LocalSet:
			idx, _ := read_varuint(&r, u32)
			c.virtual_sp -= 1
			append(&c.code, VM_Instruction{op = .LocalSet, arg0 = i64(idx)})

		case .LocalTee:
			idx, _ := read_varuint(&r, u32)
			append(&c.code, VM_Instruction{op = .LocalTee, arg0 = i64(idx)})

		case .GlobalGet:
			idx, _ := read_varuint(&r, u32)
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .GlobalGet, arg0 = i64(idx)})

		case .GlobalSet:
			idx, _ := read_varuint(&r, u32)
			c.virtual_sp -= 1
			append(&c.code, VM_Instruction{op = .GlobalSet, arg0 = i64(idx)})

		case .I32Load,
		     .I64Load,
		     .F32Load,
		     .F64Load,
		     .I32Load8_S,
		     .I32Load8_U,
		     .I32Load16_S,
		     .I32Load16_U,
		     .I64Load8_S,
		     .I64Load8_U,
		     .I64Load16_S,
		     .I64Load16_U,
		     .I64Load32_S,
		     .I64Load32_U:
			align, _ := read_varuint(&r, u32)
			offset, _ := read_varuint(&r, u32)
			vm_op := get_load_op(op)
			append(&c.code, VM_Instruction{op = vm_op, arg0 = i64(align), arg1 = i64(offset)})

		case .I32Store,
		     .I64Store,
		     .F32Store,
		     .F64Store,
		     .I32Store8,
		     .I32Store16,
		     .I64Store8,
		     .I64Store16,
		     .I64Store32:
			align, _ := read_varuint(&r, u32)
			offset, _ := read_varuint(&r, u32)
			c.virtual_sp -= 2
			vm_op := get_store_op(op)
			append(&c.code, VM_Instruction{op = vm_op, arg0 = i64(align), arg1 = i64(offset)})

		case .MemorySize:
			read_u8(&r)
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .MemorySize})

		case .MemoryGrow:
			read_u8(&r)
			append(&c.code, VM_Instruction{op = .MemoryGrow})

		case .I32Const:
			val, _ := read_varint(&r, i32)
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .Const32, arg0 = i64(val)})

		case .I64Const:
			val, _ := read_varint(&r, i64)
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .Const64, arg0 = val})

		case .F32Const:
			val_bytes, _ := read_bytes(&r, 4)
			f32_val := slice.reinterpret([]f32, val_bytes)[0]
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .Const32, arg0 = i64(transmute(u32)f32_val)})

		case .F64Const:
			val_bytes, _ := read_bytes(&r, 8)
			f64_val := slice.reinterpret([]f64, val_bytes)[0]
			c.virtual_sp += 1
			append(&c.code, VM_Instruction{op = .Const64, arg0 = i64(transmute(u64)f64_val)})

		case:
			vm_op, is_arith := get_arith_op(op)
			if is_arith {
				pop_cnt, push_cnt := get_arith_stack_change(op)
				c.virtual_sp -= pop_cnt
				c.virtual_sp += push_cnt
				append(&c.code, VM_Instruction{op = vm_op})
			} else {
				fmt.printf("Unhandled WASM instruction: 0x%02X at pos %d\n", op_byte, r.pos - 1)
				return nil, 0, false
			}
		}
	}

	return c.code[:], tot_locals_count, true
}

Block_Kind :: enum {
	Block,
	Loop,
	If,
}

get_load_op :: proc(op: Opcode) -> VM_Opcode {
	#partial switch op {
	case .I32Load:
		return .I32Load
	case .I64Load:
		return .I64Load
	case .F32Load:
		return .F32Load
	case .F64Load:
		return .F64Load
	case .I32Load8_S:
		return .I32Load8_S
	case .I32Load8_U:
		return .I32Load8_U
	case .I32Load16_S:
		return .I32Load16_S
	case .I32Load16_U:
		return .I32Load16_U
	case .I64Load8_S:
		return .I64Load8_S
	case .I64Load8_U:
		return .I64Load8_U
	case .I64Load16_S:
		return .I64Load16_S
	case .I64Load16_U:
		return .I64Load16_U
	case .I64Load32_S:
		return .I64Load32_S
	case .I64Load32_U:
		return .I64Load32_U
	case:
		panic("Not a load opcode")
	}
}

get_store_op :: proc(op: Opcode) -> VM_Opcode {
	#partial switch op {
	case .I32Store:
		return .I32Store
	case .I64Store:
		return .I64Store
	case .F32Store:
		return .F32Store
	case .F64Store:
		return .F64Store
	case .I32Store8:
		return .I32Store8
	case .I32Store16:
		return .I32Store16
	case .I64Store8:
		return .I64Store8
	case .I64Store16:
		return .I64Store16
	case .I64Store32:
		return .I64Store32
	case:
		panic("Not a store opcode")
	}
}

get_arith_op :: proc(op: Opcode) -> (VM_Opcode, bool) {
	#partial switch op {
	case .I32Eqz:
		return .I32Eqz, true
	case .I32Eq:
		return .I32Eq, true
	case .I32Ne:
		return .I32Ne, true
	case .I32Lt_S:
		return .I32Lt_S, true
	case .I32Lt_U:
		return .I32Lt_U, true
	case .I32Gt_S:
		return .I32Gt_S, true
	case .I32Gt_U:
		return .I32Gt_U, true
	case .I32Le_S:
		return .I32Le_S, true
	case .I32Le_U:
		return .I32Le_U, true
	case .I32Ge_S:
		return .I32Ge_S, true
	case .I32Ge_U:
		return .I32Ge_U, true

	case .I64Eqz:
		return .I64Eqz, true
	case .I64Eq:
		return .I64Eq, true
	case .I64Ne:
		return .I64Ne, true
	case .I64Lt_S:
		return .I64Lt_S, true
	case .I64Lt_U:
		return .I64Lt_U, true
	case .I64Gt_S:
		return .I64Gt_S, true
	case .I64Gt_U:
		return .I64Gt_U, true
	case .I64Le_S:
		return .I64Le_S, true
	case .I64Le_U:
		return .I64Le_U, true
	case .I64Ge_S:
		return .I64Ge_S, true
	case .I64Ge_U:
		return .I64Ge_U, true

	case .F32Eq:
		return .F32Eq, true
	case .F32Ne:
		return .F32Ne, true
	case .F32Lt:
		return .F32Lt, true
	case .F32Gt:
		return .F32Gt, true
	case .F32Le:
		return .F32Le, true
	case .F32Ge:
		return .F32Ge, true

	case .F64Eq:
		return .F64Eq, true
	case .F64Ne:
		return .F64Ne, true
	case .F64Lt:
		return .F64Lt, true
	case .F64Gt:
		return .F64Gt, true
	case .F64Le:
		return .F64Le, true
	case .F64Ge:
		return .F64Ge, true

	case .I32Clz:
		return .I32Clz, true
	case .I32Ctz:
		return .I32Ctz, true
	case .I32Popcnt:
		return .I32Popcnt, true
	case .I32Add:
		return .I32Add, true
	case .I32Sub:
		return .I32Sub, true
	case .I32Mul:
		return .I32Mul, true
	case .I32Div_S:
		return .I32Div_S, true
	case .I32Div_U:
		return .I32Div_U, true
	case .I32Rem_S:
		return .I32Rem_S, true
	case .I32Rem_U:
		return .I32Rem_U, true
	case .I32And:
		return .I32And, true
	case .I32Or:
		return .I32Or, true
	case .I32Xor:
		return .I32Xor, true
	case .I32Shl:
		return .I32Shl, true
	case .I32Shr_S:
		return .I32Shr_S, true
	case .I32Shr_U:
		return .I32Shr_U, true
	case .I32Rotl:
		return .I32Rotl, true
	case .I32Rotr:
		return .I32Rotr, true

	case .I64Clz:
		return .I64Clz, true
	case .I64Ctz:
		return .I64Ctz, true
	case .I64Popcnt:
		return .I64Popcnt, true
	case .I64Add:
		return .I64Add, true
	case .I64Sub:
		return .I64Sub, true
	case .I64Mul:
		return .I64Mul, true
	case .I64Div_S:
		return .I64Div_S, true
	case .I64Div_U:
		return .I64Div_U, true
	case .I64Rem_S:
		return .I64Rem_S, true
	case .I64Rem_U:
		return .I64Rem_U, true
	case .I64And:
		return .I64And, true
	case .I64Or:
		return .I64Or, true
	case .I64Xor:
		return .I64Xor, true
	case .I64Shl:
		return .I64Shl, true
	case .I64Shr_S:
		return .I64Shr_S, true
	case .I64Shr_U:
		return .I64Shr_U, true
	case .I64Rotl:
		return .I64Rotl, true
	case .I64Rotr:
		return .I64Rotr, true

	case .F32Abs:
		return .F32Abs, true
	case .F32Neg:
		return .F32Neg, true
	case .F32Ceil:
		return .F32Ceil, true
	case .F32Floor:
		return .F32Floor, true
	case .F32Trunc:
		return .F32Trunc, true
	case .F32Nearest:
		return .F32Nearest, true
	case .F32Sqrt:
		return .F32Sqrt, true
	case .F32Add:
		return .F32Add, true
	case .F32Sub:
		return .F32Sub, true
	case .F32Mul:
		return .F32Mul, true
	case .F32Div:
		return .F32Div, true
	case .F32Min:
		return .F32Min, true
	case .F32Max:
		return .F32Max, true
	case .F32Copysign:
		return .F32Copysign, true

	case .F64Abs:
		return .F64Abs, true
	case .F64Neg:
		return .F64Neg, true
	case .F64Ceil:
		return .F64Ceil, true
	case .F64Floor:
		return .F64Floor, true
	case .F64Trunc:
		return .F64Trunc, true
	case .F64Nearest:
		return .F64Nearest, true
	case .F64Sqrt:
		return .F64Sqrt, true
	case .F64Add:
		return .F64Add, true
	case .F64Sub:
		return .F64Sub, true
	case .F64Mul:
		return .F64Mul, true
	case .F64Div:
		return .F64Div, true
	case .F64Min:
		return .F64Min, true
	case .F64Max:
		return .F64Max, true
	case .F64Copysign:
		return .F64Copysign, true

	case .I32WrapI64:
		return .I32WrapI64, true
	case .I32TruncF32S:
		return .I32TruncF32S, true
	case .I32TruncF32U:
		return .I32TruncF32U, true
	case .I32TruncF64S:
		return .I32TruncF64S, true
	case .I32TruncF64U:
		return .I32TruncF64U, true
	case .I64ExtendI32S:
		return .I64ExtendI32S, true
	case .I64ExtendI32U:
		return .I64ExtendI32U, true
	case .I64TruncF32S:
		return .I64TruncF32S, true
	case .I64TruncF32U:
		return .I64TruncF32U, true
	case .I64TruncF64S:
		return .I64TruncF64S, true
	case .I64TruncF64U:
		return .I64TruncF64U, true
	case .F32ConvertI32S:
		return .F32ConvertI32S, true
	case .F32ConvertI32U:
		return .F32ConvertI32U, true
	case .F32ConvertI64S:
		return .F32ConvertI64S, true
	case .F32ConvertI64U:
		return .F32ConvertI64U, true
	case .F32DemoteF64:
		return .F32DemoteF64, true
	case .F64ConvertI32S:
		return .F64ConvertI32S, true
	case .F64ConvertI32U:
		return .F64ConvertI32U, true
	case .F64ConvertI64S:
		return .F64ConvertI64S, true
	case .F64ConvertI64U:
		return .F64ConvertI64U, true
	case .F64PromoteF32:
		return .F64PromoteF32, true
	case .I32ReinterpretF32:
		return .I32ReinterpretF32, true
	case .I64ReinterpretF64:
		return .I64ReinterpretF64, true
	case .F32ReinterpretI32:
		return .F32ReinterpretI32, true
	case .F64ReinterpretI64:
		return .F64ReinterpretI64, true
	}
	return {}, false
}

get_arith_stack_change :: proc(op: Opcode) -> (pop_cnt: int, push_cnt: int) {
	#partial switch op {
	case .I32Eqz,
	     .I64Eqz,
	     .I32Clz,
	     .I32Ctz,
	     .I32Popcnt,
	     .I64Clz,
	     .I64Ctz,
	     .I64Popcnt,
	     .F32Abs,
	     .F32Neg,
	     .F32Ceil,
	     .F32Floor,
	     .F32Trunc,
	     .F32Nearest,
	     .F32Sqrt,
	     .F64Abs,
	     .F64Neg,
	     .F64Ceil,
	     .F64Floor,
	     .F64Trunc,
	     .F64Nearest,
	     .F64Sqrt,
	     .I32WrapI64,
	     .I32TruncF32S,
	     .I32TruncF32U,
	     .I32TruncF64S,
	     .I32TruncF64U,
	     .I64ExtendI32S,
	     .I64ExtendI32U,
	     .I64TruncF32S,
	     .I64TruncF32U,
	     .I64TruncF64S,
	     .I64TruncF64U,
	     .F32ConvertI32S,
	     .F32ConvertI32U,
	     .F32ConvertI64S,
	     .F32ConvertI64U,
	     .F32DemoteF64,
	     .F64ConvertI32S,
	     .F64ConvertI32U,
	     .F64ConvertI64S,
	     .F64ConvertI64U,
	     .F64PromoteF32,
	     .I32ReinterpretF32,
	     .I64ReinterpretF64,
	     .F32ReinterpretI32,
	     .F64ReinterpretI64:
		return 1, 1
	case:
		return 2, 1
	}
}
