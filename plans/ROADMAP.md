# Wasmr WebAssembly Interpreter Roadmap

> **Location:** [`projects/wasmr/plans/ROADMAP.md`](file:///Users/prakash/Documents/Repositories/projects/wasmr/plans/ROADMAP.md)  
> **Subsystem:** [`projects/wasmr/`](file:///Users/prakash/Documents/Repositories/projects/wasmr)  
> **Tech Stack:** Odin  
> **Mission:** Modular, embeddable WebAssembly (Wasm) bytecode interpreter and runtime engine written in pure Odin.

---

## ⚡ 1. Now (Committed / Active Execution)

| Feature ID | Initiative | Plan Link | Status | Target |
| :--- | :--- | :--- | :--- | :--- |
| `FEAT-WASMR-CORE` | **WASM MVP Bytecode Decoding & Execution**: Complete stack machine execution of core Wasm MVP instructions. | [`README.md`](../README.md) | **Implemented / Gated** | Q4 2026 |
| `FEAT-WASMR-PACKAGING` | **Standalone CLI & Library Packaging**: Release pipeline and Homebrew distribution (`FEAT-PUBLIC-RELEASE`). | [`../../plans/active/public_projects_publishing_roadmap.md`](../../plans/active/public_projects_publishing_roadmap.md) | **Active** | Q4 2026 |

---

## ⏳ 2. Next (Scoped & Queued)

| Feature ID | Initiative | Plan Link | Status | Target |
| :--- | :--- | :--- | :--- | :--- |
| `FEAT-WASMR-WASI-PREVIEW1` | **WASI Preview 1 Host Imports**: File system, clock, and stdio host call support for running WASI binaries. | [`README.md`](../README.md) | **Next** | Q1 2027 |
| `FEAT-WASMR-SIMD` | **SIMD-128 Instruction Support**: 128-bit vector operations mapped to native CPU vector extensions (NEON/AVX). | [`README.md`](../README.md) | **Next** | Q1 2027 |

---

## 🏁 3. Verification & Operational Commands

- **Build Wasmr**: `odin build src -out:bin/wasmr`
- **Run Tests**: `odin test src`
