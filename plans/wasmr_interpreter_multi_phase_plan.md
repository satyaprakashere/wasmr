# Wasmr Modular WebAssembly Interpreter: Detailed Multi-Phase Execution Plan

> **Location:** [`projects/wasmr/plans/wasmr_interpreter_multi_phase_plan.md`](file:///Users/prakash/Documents/Repositories/projects/wasmr/plans/wasmr_interpreter_multi_phase_plan.md)  
> **Subsystem:** [`projects/wasmr/`](file:///Users/prakash/Documents/Repositories/projects/wasmr)  
> **Tech Stack:** Odin  
> **Status:** Active Master Specification  
> **Target Timeline:** Q4 2026 – Q2 2027

---

## 📖 Canonical Literature Ingestion & Virtual Machine Foundations

This plan ingests literature on virtual machine construction, stack interpreters, and bytecode execution:

1. **Thorsten Ball**: *Writing an Interpreter in Go* ([`pdfs/Compilers & Runtime Systems/writing an INTERPRETER in go.pdf`](file:///Users/prakash/Documents/Repositories/pdfs/Compilers%20%26%20Runtime%20Systems/writing%20an%20INTERPRETER%20in%20go.pdf))
   - **Applied Principle**: Clean recursive-descent bytecode decoders, evaluation environments, operand stack framing, and error handling without external runtime bloat.
2. **WebAssembly Working Group**: *Wasm:k WebAssembly Semantics & Formal Specification* ([`pdfs/Programming Languages & Paradigms/wasm:k.pdf`](file:///Users/prakash/Documents/Repositories/pdfs/Programming%20Languages%20&%20Paradigms/wasm:k.pdf))
   - **Applied Principle**: Operational semantics of WebAssembly core specification. Structured control flow (`block`, `loop`, `if`, `br_table`), linear memory safety, type validation, and table call indirect dispatch.
3. **Tim Lindholm et al.**: *The Java Virtual Machine Specification* ([`pdfs/Programming Languages & Paradigms/jvms8.pdf`](file:///Users/prakash/Documents/Repositories/pdfs/Programming%20Languages%20&%20Paradigms/jvms8.pdf))
   - **Applied Principle**: Bytecode verification algorithms, operand stack depth analysis, and constant pool indexing.

---

## ⚡ Multi-Phase Execution Roadmap

```mermaid
flowchart LR
    P1["Phase 1: Wasm MVP Stack Machine"] --> P2["Phase 2: WASI Preview 1 Host Imports"]
    P2 --> P3["Phase 3: SIMD-128 Instruction Support"]
    P3 --> P4["Phase 4: Direct Bytecode Threading"]
    P4 --> P5["Phase 5: Embeddable Host & Packaging"]
```

### Phase 1: Core Wasm MVP Bytecode Execution (Q4 2026 - Implemented)
- **Features**:
  - Full binary module parser (`magic`, `version`, sections: type, func, table, mem, global, export, code).
  - Operand stack machine executing integer/float arithmetic, local variables, and structured control flow.
- **Verification**: Passes core WebAssembly specification test suite.

### Phase 2: WASI Preview 1 Host Calls (Q1 2027)
- **Objective**: Run command-line WASI binaries without external runtimes (like Wasmtime or Wasmer).
- **Implementation**:
  - Implement host imports for `wasi_snapshot_preview1`: `fd_write`, `fd_read`, `clock_time_get`, `proc_exit`, `random_get`.
  - Secure sandboxing: Mapping guest file descriptors to virtual sandboxed directory roots.
- **Verification**: `bin/wasmr run test_wasi.wasm` prints expected outputs to stdout.

### Phase 3: SIMD-128 Vector Extension (Q1 2027)
- **Objective**: Accelerate multimedia, cryptography, and neural tensor kernels.
- **Implementation**:
  - Decode `0xfd` opcode prefix for 128-bit vector instructions.
  - Map v128 operations to native ARM NEON on Apple Silicon and AVX2 on x86_64.
- **Verification**: Vectorized matrix multiplication test shows 3.5x speedup over scalar loops.

### Phase 4: Direct Threaded Code Interpretation (Q2 2027)
- **Objective**: Eliminate switch-statement dispatch overhead in the inner execution loop.
- **Implementation**:
  - Pre-decode bytecode into array of function pointers / labels.
  - Inline operand fetches directly into instruction handlers.
- **Verification**: Microbenchmark executes 100M instructions with 2x lower CPU cycle count.

### Phase 5: Embeddable Host Library & Public CLI Packaging (Q2 2027)
- **Objective**: Embed Wasmr in AppRunner (for Zed extensions) and Pristine (for browser extensions).
- **Implementation**:
  - Export clean C-ABI and Odin library interface: `wasmr_init()`, `wasmr_load_module()`, `wasmr_call()`.
  - Package standalone CLI binary for Homebrew and GitHub release (`FEAT-PUBLIC-RELEASE`).
- **Verification**: AppRunner loads a Zed extension `.wasm` file using Wasmr and registers modal commands.
