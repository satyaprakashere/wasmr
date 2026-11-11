# wasmr: WebAssembly Interpreter and Runtime in Odin

A clean, modular WebAssembly (Wasm) bytecode interpreter and runtime engine written entirely in **Odin**.

## Capabilities

- Interprets Wasm binary modules (`.wasm`) following the WebAssembly Core Specification.
- Host function import bindings (`host_print_i32`, `host_print_i64`, `host_print_f32`).
- Memory bounds checking and stack validation.

## Building & Running

```bash
odin run main.odin -file
```
