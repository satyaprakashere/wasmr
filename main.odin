package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "wasm"

host_print_i32 :: proc(instance: ^wasm.ModuleInstance, args: []u64) -> []u64 {
	val := i32(args[0])
	fmt.printf("[Host print_i32]: %d\n", val)
	return nil
}

host_print_i64 :: proc(instance: ^wasm.ModuleInstance, args: []u64) -> []u64 {
	val := i64(args[0])
	fmt.printf("[Host print_i64]: %d\n", val)
	return nil
}

host_print_f32 :: proc(instance: ^wasm.ModuleInstance, args: []u64) -> []u64 {
	val := wasm.to_f32(args[0])
	fmt.printf("[Host print_f32]: %f\n", val)
	return nil
}

host_print_f64 :: proc(instance: ^wasm.ModuleInstance, args: []u64) -> []u64 {
	val := wasm.to_f64(args[0])
	fmt.printf("[Host print_f64]: %f\n", val)
	return nil
}

host_print_char :: proc(instance: ^wasm.ModuleInstance, args: []u64) -> []u64 {
	val := rune(args[0])
	fmt.printf("%c", val)
	return nil
}

main :: proc() {
	args := os.args
	if len(args) < 2 {
		fmt.println("Usage: wasmr <wasm-file> [function-name] [args...]")
		os.exit(1)
	}

	wasm_path := args[1]

	// Read WASM file
	data, err := os.read_entire_file(wasm_path, context.allocator)
	if err != nil {
		fmt.printf("Failed to read file: %s (error: %v)\n", wasm_path, err)
		os.exit(1)
	}
	defer delete(data)

	// Parse module
	mod, parse_err := wasm.parse_module(data)
	if parse_err != .None {
		fmt.printf("Failed to parse module: %v\n", parse_err)
		os.exit(1)
	}

	fmt.printf("Successfully parsed module %s!\n", wasm_path)
	fmt.printf("  Types: %d\n", len(mod.types))
	fmt.printf("  Imports: %d\n", len(mod.imports))
	fmt.printf("  Functions: %d\n", len(mod.functions))
	fmt.printf("  Tables: %d\n", len(mod.tables))
	fmt.printf("  Memories: %d\n", len(mod.memories))
	fmt.printf("  Globals: %d\n", len(mod.globals))
	fmt.printf("  Exports: %d\n", len(mod.exports))

	// Setup Store
	store := wasm.Store {
		funcs    = make([dynamic]wasm.FunctionInstance),
		tables   = make([dynamic]wasm.TableInstance),
		memories = make([dynamic]wasm.MemoryInstance),
		globals  = make([dynamic]wasm.GlobalInstance),
	}

	// Register Host functions in store for spectest/env module imports
	imports := make([dynamic]wasm.ImportInstance)

	// Register print_i32
	print_i32_idx := u32(len(store.funcs))
	append(
		&store.funcs,
		wasm.FunctionInstance {
			type = wasm.FuncType{params = {.I32}, results = {}},
			kind = wasm.HostFunc{proc_ptr = host_print_i32},
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "spectest",
			name = "print_i32",
			kind = .Func,
			index = print_i32_idx,
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "env",
			name = "print_i32",
			kind = .Func,
			index = print_i32_idx,
		},
	)

	// Register print_i64
	print_i64_idx := u32(len(store.funcs))
	append(
		&store.funcs,
		wasm.FunctionInstance {
			type = wasm.FuncType{params = {.I64}, results = {}},
			kind = wasm.HostFunc{proc_ptr = host_print_i64},
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "spectest",
			name = "print_i64",
			kind = .Func,
			index = print_i64_idx,
		},
	)

	// Register print_f32
	print_f32_idx := u32(len(store.funcs))
	append(
		&store.funcs,
		wasm.FunctionInstance {
			type = wasm.FuncType{params = {.F32}, results = {}},
			kind = wasm.HostFunc{proc_ptr = host_print_f32},
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "spectest",
			name = "print_f32",
			kind = .Func,
			index = print_f32_idx,
		},
	)

	// Register print_f64
	print_f64_idx := u32(len(store.funcs))
	append(
		&store.funcs,
		wasm.FunctionInstance {
			type = wasm.FuncType{params = {.F64}, results = {}},
			kind = wasm.HostFunc{proc_ptr = host_print_f64},
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "spectest",
			name = "print_f64",
			kind = .Func,
			index = print_f64_idx,
		},
	)

	// Register print_char
	print_char_idx := u32(len(store.funcs))
	append(
		&store.funcs,
		wasm.FunctionInstance {
			type = wasm.FuncType{params = {.I32}, results = {}},
			kind = wasm.HostFunc{proc_ptr = host_print_char},
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "spectest",
			name = "print_char",
			kind = .Func,
			index = print_char_idx,
		},
	)
	append(
		&imports,
		wasm.ImportInstance {
			module = "env",
			name = "print_char",
			kind = .Func,
			index = print_char_idx,
		},
	)

	// Instantiate Module
	instance, inst_err := wasm.instantiate_module(&store, &mod, imports[:])
	if inst_err != .None {
		fmt.printf("Failed to instantiate module: %v\n", inst_err)
		os.exit(1)
	}

	fmt.println("Module successfully instantiated!")

	// Decide function to run
	target_func_name := "main"
	target_args_start := 2
	if len(args) >= 3 {
		target_func_name = args[2]
		target_args_start = 3
	}

	// Look up export
	export, has_exp := instance.exports[target_func_name]
	if !has_exp || export.kind != .Func {
		// Try fallback to "_start"
		if target_func_name == "main" {
			export, has_exp = instance.exports["_start"]
			if !has_exp || export.kind != .Func {
				fmt.println("Error: Exported function 'main' or '_start' not found.")
				os.exit(1)
			}
		} else {
			fmt.printf("Error: Exported function '%s' not found.\n", target_func_name)
			os.exit(1)
		}
	}

	func_inst_idx := export.index
	func_inst := &store.funcs[func_inst_idx]

	// Parse arguments
	passed_args := make([dynamic]u64)
	arg_index := 0
	for i in target_args_start ..< len(args) {
		if arg_index >= len(func_inst.type.params) {
			break
		}
		expected_type := func_inst.type.params[arg_index]
		raw_arg := args[i]

		switch expected_type {
		case .I32:
			val, _ := strconv.parse_int(raw_arg)
			append(&passed_args, u64(u32(val)))
		case .I64:
			val, _ := strconv.parse_int(raw_arg)
			append(&passed_args, u64(val))
		case .F32:
			val, _ := strconv.parse_f32(raw_arg)
			append(&passed_args, wasm.from_f32(val))
		case .F64:
			val, _ := strconv.parse_f64(raw_arg)
			append(&passed_args, wasm.from_f64(val))
		}
		arg_index += 1
	}

	// Verify we parsed enough arguments
	if len(passed_args) < len(func_inst.type.params) {
		fmt.printf(
			"Warning: Expected %d arguments, but only got %d. Padding with zeros.\n",
			len(func_inst.type.params),
			len(passed_args),
		)
		for len(passed_args) < len(func_inst.type.params) {
			append(&passed_args, 0)
		}
	}

	// Setup VM and execute
	vm := wasm.init_vm(&store)
	defer wasm.free_vm(&vm)

	fmt.printf("Executing function '%s'...\n", target_func_name)
	results := wasm.execute_wasm(&vm, func_inst_idx, passed_args[:])

	fmt.print("Result: ")
	if len(results) == 0 {
		fmt.println("void")
	} else {
		for i in 0 ..< len(results) {
			ret_type := func_inst.type.results[i]
			switch ret_type {
			case .I32:
				fmt.printf("%d ", i32(results[i]))
			case .I64:
				fmt.printf("%d ", i64(results[i]))
			case .F32:
				fmt.printf("%f ", wasm.to_f32(results[i]))
			case .F64:
				fmt.printf("%f ", wasm.to_f64(results[i]))
			}
		}
		fmt.println()
	}
}
