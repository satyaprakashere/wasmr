package wasm

Module :: struct {
	types:        []FuncType,
	imports:      []Import,
	functions:    []TypeIdx, // maps function index to type index
	tables:       []TableType,
	memories:     []MemoryType,
	globals:      []Global,
	exports:      []Export,
	start_idx:    Maybe(u32),
	elements:     []Element,
	codes:        []FuncCode,
	datas:        []Data,
}

// Memory size in bytes per WASM page
PAGE_SIZE :: 65536
