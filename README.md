# wasmr: WebAssembly Interpreter and Runtime in Odin

> **Location:** [`wasmr/`](file:///Users/prakash/Documents/Repositories/projects/wasmr)  
> **Stack:** Pure Odin  
> **Roadmap:** [`wasmr/plans/ROADMAP.md`](plans/ROADMAP.md)

---

## 1. Overview

`wasmr` is a clean, modular WebAssembly (`.wasm`) bytecode interpreter and runtime engine written entirely in **Odin**, designed for embedding, host-function bridging, and deterministic execution without external C/Rust dependencies.

---

## 2. Architecture & Directory Structure

```text
wasmr/
├── main.odin      # CLI entrypoint & sample Wasm runner
├── wasm/          # Modular binary decoder, stack VM, linear memory, and host bindings
├── plans/         # Architecture roadmap & multi-phase execution specs
└── bin/           # Compiled native binary (bin/wasmr)
```

---

## 3. Capabilities

- **Binary Module Decoder**: Parses `.wasm` magic/version headers and core sections (`Type`, `Import`, `Function`, `Table`, `Memory`, `Global`, `Export`, `Start`, `Element`, `Code`, `Data`).
- **Host Function Imports**: Supports host-call bindings such as `host_print_i32`, `host_print_i64`, and `host_print_f32`.
- **Safety Invariants**: Linear memory bounds checking and operand stack validation.

---

## 4. Building, Running & Testing

```bash
# Build via monorepo manager
go run scripts/manage.go build -target wasmr

# Or build & run directly with Odin
cd wasmr
odin build . -file:main.odin -out:bin/wasmr -o:speed
odin run main.odin -file

# Run unit tests
odin test wasm -define:ODIN_TEST_THREADS=1
```

---

## 🏆 Competitive Landscape & Sovereign Advantage

| Dimension | Benchmark |
| :--- | :--- |
| **Direct Competitors** | Wasmtime, Wasmer, wazero |
| **Where Competitors Excel** | Cranelift/LLVM JIT speed and full WASI preview2 |
| **Our Sovereign Advantage** | Modular, inspectable Odin WebAssembly bytecode interpreter & runtime |
| **Next Gap-Closing Targets** | Register-VM fast path, fuel metering, and WASIX socket host functions |
