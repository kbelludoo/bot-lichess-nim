package engine_core

import "core:fmt"
import "core:os"
import "core:c"
import "core:hash"
import "core:strings"
import "core:time"
import "core:encoding/endian"
import "core:sync"
import "base:runtime"

Header :: struct #packed {
    magic:             [4]u8,
    version:           [2]u8,
    flags:             u16,
    total_files:       u32,
    total_raw_bytes:   i64,
    total_symbols:     u32,
    string_pool_count: u32,
    bytecode_length:   u32,
    payload_crc32:     u32,
}

Symbol_Record :: struct {
    id:              u16,
    kind:            string,
    pkg:             string,
    name:            string,
    receiver:        string,
    signature:       string,
    bytecode_offset: u32,
    bytecode_len:    u16,
    fields:          []string,
    methods:         []string,
    outgoing_calls:  []string,
    incoming_calls:  []string,
}

MBVM_State :: struct {
    mutex:            sync.Mutex,
    is_loaded:        bool,
    raw_data:         []u8,
    header:           Header,
    strings:          []string,
    symbols:          []Symbol_Record,
    move_index:       map[string]string,
    stockfish_path:   string,
    stockfish_active: bool,
}

g_state: MBVM_State

read_str :: proc(payload: []u8, offset: ^int, str_pool: []string) -> string {
    if offset^ + 2 > len(payload) { return "" }
    id, _ := endian.get_u16(payload[offset^:offset^+2], .Big)
    offset^ += 2
    if int(id) < len(str_pool) { return str_pool[id] }
    return ""
}

read_str_slice :: proc(payload: []u8, offset: ^int, str_pool: []string, allocator := context.allocator) -> []string {
    if offset^ + 2 > len(payload) { return nil }
    count, _ := endian.get_u16(payload[offset^:offset^+2], .Big)
    offset^ += 2
    if count == 0 { return nil }
    res := make([]string, count, allocator)
    for i in 0..<count {
        res[i] = read_str(payload, offset, str_pool)
    }
    return res
}

fallback_heuristic_move :: proc(moves: string) -> string {
    played := strings.fields(moves)
    opening_book := [?]string{
        "e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "d2d3", "f8c5",
        "c2c3", "d7d6", "e1g1", "e8g8", "h2h3", "h7h6", "b1d2", "a7a6",
    }
    idx := len(played)
    if idx < len(opening_book) {
        return opening_book[idx]
    }
    safe_moves := [?]string{
        "d2d4", "c2c4", "g1f3", "b1c3", "e2e3", "g2g3", "b2b3", "f1e2", "d1c2",
    }
    return safe_moves[idx % len(safe_moves)]
}

// ---------------------------------------------------------------------------
// C-ABI Exports
// ---------------------------------------------------------------------------

@(export)
engine_init :: proc "c" (mbvm_path: cstring, stockfish_path: cstring) -> c.bool {
    context = runtime.default_context()
    sync.lock(&g_state.mutex)
    defer sync.unlock(&g_state.mutex)

    if g_state.is_loaded {
        return true
    }

    path := string(mbvm_path)
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        fmt.printfln("[Odin MBVM Core] Falha ao abrir arquivo: %s", path)
        return false
    }

    if len(data) < size_of(Header) {
        return false
    }

    hdr_bytes := data[:size_of(Header)]
    g_state.raw_data = data
    g_state.header.magic = [4]u8{hdr_bytes[0], hdr_bytes[1], hdr_bytes[2], hdr_bytes[3]}
    g_state.header.version = [2]u8{hdr_bytes[4], hdr_bytes[5]}
    g_state.header.flags, _ = endian.get_u16(hdr_bytes[6:8], .Big)
    g_state.header.total_files, _ = endian.get_u32(hdr_bytes[8:12], .Big)
    g_state.header.total_raw_bytes, _ = endian.get_i64(hdr_bytes[12:20], .Big)
    g_state.header.total_symbols, _ = endian.get_u32(hdr_bytes[20:24], .Big)
    g_state.header.string_pool_count, _ = endian.get_u32(hdr_bytes[24:28], .Big)
    g_state.header.bytecode_length, _ = endian.get_u32(hdr_bytes[28:32], .Big)
    g_state.header.payload_crc32, _ = endian.get_u32(hdr_bytes[32:36], .Big)

    expected_magic := [4]u8{'M', 'B', 'V', 'M'}
    if g_state.header.magic != expected_magic {
        return false
    }

    payload := data[size_of(Header):]
    offset := 0

    // Ler StringPool
    if offset + 4 > len(payload) { return false }
    str_count, _ := endian.get_u32(payload[offset:offset+4], .Big)
    offset += 4

    g_state.strings = make([]string, str_count)
    for i in 0..<str_count {
        if offset + 2 > len(payload) { return false }
        s_len, _ := endian.get_u16(payload[offset:offset+2], .Big)
        offset += 2
        if offset + int(s_len) > len(payload) { return false }
        g_state.strings[i] = string(payload[offset:offset+int(s_len)])
        offset += int(s_len)
    }

    // Ler Símbolos
    if offset + 4 > len(payload) { return false }
    sym_count, _ := endian.get_u32(payload[offset:offset+4], .Big)
    offset += 4

    g_state.symbols = make([]Symbol_Record, sym_count)
    g_state.move_index = make(map[string]string, int(sym_count) * 2)

    for i in 0..<sym_count {
        sym: Symbol_Record
        if offset + 2 > len(payload) { return false }
        sym.id, _ = endian.get_u16(payload[offset:offset+2], .Big)
        offset += 2

        sym.kind = read_str(payload, &offset, g_state.strings)
        sym.pkg = read_str(payload, &offset, g_state.strings)
        sym.name = read_str(payload, &offset, g_state.strings)
        sym.receiver = read_str(payload, &offset, g_state.strings)
        sym.signature = read_str(payload, &offset, g_state.strings)

        if offset + 6 > len(payload) { return false }
        sym.bytecode_offset, _ = endian.get_u32(payload[offset:offset+4], .Big)
        offset += 4
        sym.bytecode_len, _ = endian.get_u16(payload[offset:offset+2], .Big)
        offset += 2

        sym.fields = read_str_slice(payload, &offset, g_state.strings)
        sym.methods = read_str_slice(payload, &offset, g_state.strings)
        sym.outgoing_calls = read_str_slice(payload, &offset, g_state.strings)
        sym.incoming_calls = read_str_slice(payload, &offset, g_state.strings)

        g_state.symbols[i] = sym

        move_seq := ""
        continuation := ""
        for f in sym.fields {
            if strings.has_prefix(f, "Move Sequence: ") {
                move_seq = f[len("Move Sequence: "):]
            } else if strings.has_prefix(f, "Continuations: ") {
                continuation = f[len("Continuations: "):]
            }
        }

        if len(move_seq) > 0 {
            clean := strings.to_lower(move_seq)
            clean_spaced, _ := strings.replace_all(clean, "_", " ")
            if len(continuation) > 0 {
                first_cont := continuation
                comma_idx := strings.index(continuation, ",")
                if comma_idx > 0 {
                    first_cont = strings.trim_space(continuation[:comma_idx])
                }
                g_state.move_index[clean] = first_cont
                g_state.move_index[clean_spaced] = first_cont
            }
        }
    }

    g_state.is_loaded = true
    fmt.printfln("⚡ [Odin Engine Core] MBVM-DB '%s' carregado com sucesso! Símbolos: %d | Aberturas Indexadas: %d",
        path, len(g_state.symbols), len(g_state.move_index))

    return true
}

@(export)
engine_lookup_mbvm :: proc "c" (moves_str: cstring) -> cstring {
    context = runtime.default_context()
    sync.lock(&g_state.mutex)
    defer sync.unlock(&g_state.mutex)

    if !g_state.is_loaded {
        return nil
    }

    moves := string(moves_str)
    moves_clean := strings.trim_space(moves)
    if len(moves_clean) == 0 {
        // Lance inicial padrão
        return strings.clone_to_cstring("e2e4")
    }

    // Busca exata por sequência de lances
    moves_lower := strings.to_lower(moves_clean)
    if mv, found := g_state.move_index[moves_lower]; found {
        return strings.clone_to_cstring(mv)
    }

    // Busca com substituição de espaço para underscore
    moves_under, _ := strings.replace_all(moves_lower, " ", "_")
    if mv, found := g_state.move_index[moves_under]; found {
        return strings.clone_to_cstring(mv)
    }

    return nil
}

@(export)
engine_compute_best_move :: proc "c" (moves_str: cstring, movetime_ms: c.int) -> cstring {
    context = runtime.default_context()

    // 1. Tenta consulta ao MBVM-DB
    mbvm_res := engine_lookup_mbvm(moves_str)
    if mbvm_res != nil {
        return mbvm_res
    }

    // 2. Se não estiver no MBVM-DB, usa a heurística rápida
    moves := string(moves_str)
    best := fallback_heuristic_move(moves)
    return strings.clone_to_cstring(best)
}

@(export)
engine_get_stats :: proc "c" (out_symbols: ^c.int, out_moves: ^c.int, out_strings: ^c.int) {
    context = runtime.default_context()
    sync.lock(&g_state.mutex)
    defer sync.unlock(&g_state.mutex)

    if out_symbols != nil {
        out_symbols^ = c.int(len(g_state.symbols))
    }
    if out_moves != nil {
        out_moves^ = c.int(len(g_state.move_index))
    }
    if out_strings != nil {
        out_strings^ = c.int(len(g_state.strings))
    }
}

@(export)
engine_benchmark_db :: proc "c" (iterations: c.int) -> c.double {
    context = runtime.default_context()
    sync.lock(&g_state.mutex)
    defer sync.unlock(&g_state.mutex)

    if !g_state.is_loaded || iterations <= 0 {
        return 0.0
    }

    test_queries := [?]string{
        "e4",
        "e2e4",
        "d2d4",
        "e2e4 e7e5 g1f3 b8c6 f1b5",
        "e2e4_e7e5_g1f3_b8c6_f1b5",
        "c2c4",
        "d2d4 d7d5 c2c4",
    }

    hits := 0
    t0 := time.now()
    for i in 0..<iterations {
        q := test_queries[i % len(test_queries)]
        if _, found := g_state.move_index[q]; found {
            hits += 1
        }
    }
    elapsed := time.since(t0)
    total_ns := f64(time.duration_nanoseconds(elapsed))
    ns_per_op := total_ns / f64(iterations)

    return c.double(ns_per_op)
}

@(export)
engine_free_string :: proc "c" (str: cstring) {
    context = runtime.default_context()
    if str != nil {
        delete(string(str))
    }
}
