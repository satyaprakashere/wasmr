package wasm

import "core:fmt"
import "core:bytes"

ParserError :: enum {
	None,
	Invalid_Magic,
	Invalid_Version,
	Unexpected_EOF,
	Invalid_LEB128,
	Invalid_Section_ID,
	Invalid_Value_Type,
	Invalid_Export_Kind,
	Invalid_Import_Kind,
	Invalid_Limit_Flags,
	Invalid_Func_Type_Indicator,
}

Reader :: struct {
	data: []u8,
	pos:  int,
}

read_bytes :: proc(r: ^Reader, count: int) -> ([]u8, bool) {
	if r.pos + count > len(r.data) {
		return nil, false
	}
	res := r.data[r.pos : r.pos + count]
	r.pos += count
	return res, true
}

read_u8 :: proc(r: ^Reader) -> (u8, bool) {
	if r.pos >= len(r.data) {
		return 0, false
	}
	res := r.data[r.pos]
	r.pos += 1
	return res, true
}

read_varuint :: proc(r: ^Reader, $T: typeid) -> (T, bool) {
	result: T = 0
	shift: u32 = 0
	for {
		if r.pos >= len(r.data) {
			return 0, false
		}
		b := r.data[r.pos]
		r.pos += 1
		result |= T(b & 0x7F) << shift
		if (b & 0x80) == 0 {
			break
		}
		shift += 7
		if shift >= size_of(T) * 8 {
			return 0, false
		}
	}
	return result, true
}

read_varint :: proc(r: ^Reader, $T: typeid) -> (T, bool) {
	result: T = 0
	shift: u32 = 0
	b: u8 = 0
	for {
		if r.pos >= len(r.data) {
			return 0, false
		}
		b = r.data[r.pos]
		r.pos += 1
		result |= T(b & 0x7F) << shift
		shift += 7
		if (b & 0x80) == 0 {
			break
		}
		if shift >= size_of(T) * 8 {
			return 0, false
		}
	}
	if shift < size_of(T) * 8 && (b & 0x40) != 0 {
		result |= ~T(0) << shift
	}
	return result, true
}

read_string :: proc(r: ^Reader) -> (string, bool) {
	length, ok := read_varuint(r, u32)
	if !ok {
		return "", false
	}
	bytes_data, ok_bytes := read_bytes(r, int(length))
	if !ok_bytes {
		return "", false
	}
	return string(bytes_data), true
}

read_limits :: proc(r: ^Reader) -> (Limits, bool) {
	flags, ok := read_u8(r)
	if !ok {
		return {}, false
	}
	min, ok_min := read_varuint(r, u32)
	if !ok_min {
		return {}, false
	}
	max: u32 = 0
	has_max := false
	if flags == 0x01 {
		max, ok = read_varuint(r, u32)
		if !ok {
			return {}, false
		}
		has_max = true
	} else if flags != 0x00 {
		return {}, false
	}
	return Limits{min = min, max = max, has_max = has_max}, true
}

read_init_expr :: proc(r: ^Reader) -> ([]u8, bool) {
	start := r.pos
	depth := 1
	for {
		if r.pos >= len(r.data) {
			return nil, false
		}
		b := r.data[r.pos]
		r.pos += 1
		if b == u8(Opcode.Block) || b == u8(Opcode.Loop) || b == u8(Opcode.If) {
			depth += 1
		} else if b == u8(Opcode.End) {
			depth -= 1
			if depth == 0 {
				break
			}
		}
	}
	return r.data[start : r.pos], true
}

parse_val_type :: proc(r: ^Reader) -> (ValType, bool) {
	b, ok := read_u8(r)
	if !ok {
		return {}, false
	}
	switch b {
	case 0x7F:
		return .I32, true
	case 0x7E:
		return .I64, true
	case 0x7D:
		return .F32, true
	case 0x7C:
		return .F64, true
	}
	return {}, false
}

parse_module :: proc(data: []u8) -> (mod: Module, err: ParserError) {
	r := Reader{data = data, pos = 0}

	// Read Magic & Version
	magic, ok := read_bytes(&r, 4)
	if !ok || !bytes.equal(magic, []u8{0x00, 0x61, 0x73, 0x6D}) {
		return {}, .Invalid_Magic
	}
	version, ok_ver := read_bytes(&r, 4)
	if !ok_ver || !bytes.equal(version, []u8{0x01, 0x00, 0x00, 0x00}) {
		return {}, .Invalid_Version
	}

	types: [dynamic]FuncType
	imports: [dynamic]Import
	functions: [dynamic]TypeIdx
	tables: [dynamic]TableType
	memories: [dynamic]MemoryType
	globals: [dynamic]Global
	exports: [dynamic]Export
	start_idx: Maybe(u32)
	elements: [dynamic]Element
	codes: [dynamic]FuncCode
	datas: [dynamic]Data

	for r.pos < len(r.data) {
		sec_id, sec_ok := read_u8(&r)
		if !sec_ok {
			return {}, .Unexpected_EOF
		}
		sec_len, len_ok := read_varuint(&r, u32)
		if !len_ok {
			return {}, .Invalid_LEB128
		}

		if r.pos + int(sec_len) > len(r.data) {
			return {}, .Unexpected_EOF
		}

		sec_data := r.data[r.pos : r.pos + int(sec_len)]
		sec_reader := Reader{data = sec_data, pos = 0}
		r.pos += int(sec_len)

		switch sec_id {
		case 0: // Custom Section (skip)
			continue

		case 1: // Type Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				form, form_ok := read_u8(&sec_reader)
				if !form_ok || form != 0x60 {
					return {}, .Invalid_Func_Type_Indicator
				}
				param_cnt, p_ok := read_varuint(&sec_reader, u32)
				params := make([]ValType, param_cnt)
				for j in 0 ..< param_cnt {
					params[j], _ = parse_val_type(&sec_reader)
				}
				res_cnt, r_ok := read_varuint(&sec_reader, u32)
				results := make([]ValType, res_cnt)
				for j in 0 ..< res_cnt {
					results[j], _ = parse_val_type(&sec_reader)
				}
				append(&types, FuncType{params = params, results = results})
			}

		case 2: // Import Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				mod_name, _ := read_string(&sec_reader)
				field_name, _ := read_string(&sec_reader)
				kind_byte, _ := read_u8(&sec_reader)
				kind := ImportKind(kind_byte)
				desc: ImportDesc
				switch kind {
				case .Func:
					t_idx, _ := read_varuint(&sec_reader, u32)
					desc = TypeIdx(t_idx)
				case .Table:
					elem_type, _ := read_u8(&sec_reader)
					lims, _ := read_limits(&sec_reader)
					desc = TableType{elem_type = elem_type, limits = lims}
				case .Mem:
					lims, _ := read_limits(&sec_reader)
					desc = MemoryType{limits = lims}
				case .Global:
					val_type, _ := parse_val_type(&sec_reader)
					mut_byte, _ := read_u8(&sec_reader)
					desc = GlobalType{val_type = val_type, mutable = mut_byte == 0x01}
				case:
					return {}, .Invalid_Import_Kind
				}
				append(&imports, Import{module = mod_name, name = field_name, kind = kind, desc = desc})
			}

		case 3: // Function Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				t_idx, _ := read_varuint(&sec_reader, u32)
				append(&functions, TypeIdx(t_idx))
			}

		case 4: // Table Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				elem_type, _ := read_u8(&sec_reader)
				lims, _ := read_limits(&sec_reader)
				append(&tables, TableType{elem_type = elem_type, limits = lims})
			}

		case 5: // Memory Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				lims, _ := read_limits(&sec_reader)
				append(&memories, MemoryType{limits = lims})
			}

		case 6: // Global Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				val_type, _ := parse_val_type(&sec_reader)
				mut_byte, _ := read_u8(&sec_reader)
				init, _ := read_init_expr(&sec_reader)
				append(&globals, Global{
					type = GlobalType{val_type = val_type, mutable = mut_byte == 0x01},
					init_expr = init,
				})
			}

		case 7: // Export Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				name, _ := read_string(&sec_reader)
				kind_byte, _ := read_u8(&sec_reader)
				kind := ExportKind(kind_byte)
				idx, _ := read_varuint(&sec_reader, u32)
				append(&exports, Export{name = name, desc = ExportDesc{kind = kind, index = idx}})
			}

		case 8: // Start Section
			idx, _ := read_varuint(&sec_reader, u32)
			start_idx = idx

		case 9: // Element Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				table_idx, _ := read_varuint(&sec_reader, u32)
				offset, _ := read_init_expr(&sec_reader)
				func_cnt, _ := read_varuint(&sec_reader, u32)
				funcs := make([]u32, func_cnt)
				for j in 0 ..< func_cnt {
					funcs[j], _ = read_varuint(&sec_reader, u32)
				}
				append(&elements, Element{
					table_idx = table_idx,
					offset_expr = offset,
					init_funcs = funcs,
				})
			}

		case 10: // Code Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				body_size, _ := read_varuint(&sec_reader, u32)
				body_data, _ := read_bytes(&sec_reader, int(body_size))
				body_reader := Reader{data = body_data, pos = 0}

				local_cnt, _ := read_varuint(&body_reader, u32)
				local_decls := make([]Locals, local_cnt)
				for j in 0 ..< local_cnt {
					cnt, _ := read_varuint(&body_reader, u32)
					val_type, _ := parse_val_type(&body_reader)
					local_decls[j] = Locals{count = cnt, type = val_type}
				}

				body_bytes := body_reader.data[body_reader.pos:]
				append(&codes, FuncCode{locals = local_decls, body = body_bytes})
			}

		case 11: // Data Section
			count, _ := read_varuint(&sec_reader, u32)
			for i in 0 ..< count {
				mem_idx, _ := read_varuint(&sec_reader, u32)
				offset, _ := read_init_expr(&sec_reader)
				byte_cnt, _ := read_varuint(&sec_reader, u32)
				init_bytes, _ := read_bytes(&sec_reader, int(byte_cnt))
				append(&datas, Data{
					mem_idx = mem_idx,
					offset_expr = offset,
					init_bytes = init_bytes,
				})
			}
		}
	}

	mod = Module{
		types = types[:],
		imports = imports[:],
		functions = functions[:],
		tables = tables[:],
		memories = memories[:],
		globals = globals[:],
		exports = exports[:],
		start_idx = start_idx,
		elements = elements[:],
		codes = codes[:],
		datas = datas[:],
	}
	return mod, .None
}
