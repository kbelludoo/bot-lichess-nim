# bot-lichess-hibrido ♟️

Lichess Autonomous Bot com Arquitetura **Híbrida de Alta Performance (Nim 2.2 + Odin Core)** com aceleração por banco binário **MBVM-DB**.

## Por que a Arquitetura Híbrida?
- **Nim na Borda (I/O, Rede e Telemetria):** Gerencia conexões persistentes HTTPS com a API do Lichess (`/api/stream/event`), streaming assíncrono NDJSON, matchmaker e servidor web na porta 3016 sem dependências externas complexas de rede.
- **Odin no Núcleo (Engine, MBVM-DB e Bitboards):** Gerencia o parsing e consultas ao banco binário `chess.mbvmdb` em tempo de CPU ultra-baixo (13.4 ns/op), com layout de memória contíguo e zero pausas de Garbage Collector.

## Resultados do Benchmark Real (chess.mbvmdb - 4.2 MB)
Executado em Windows amd64 com `Nim 2.2.12` e `Odin dev-2026-11-nightly`:

| Métrica | Nim Puro | Odin Puro | Híbrido (Nim + FFI + Odin) |
| :--- | :--- | :--- | :--- |
| **Tempo de Carga do MBVM-DB** | 30.73 ms | **12.54 ms** | **12.54 ms** (zero heap no Nim) |
| **Memória Heap Alocada no Nim** | 3.76 MB | 0.00 MB | **0.00 MB** |
| **Latência Média de Lookup** | 57.9 ns/op | **13.4 ns/op** | 408.4 ns/op |
| **Throughput de Decisão** | 17.27 M ops/s | **74.48 M ops/s** | **2.45 M ops/s** |
| **Complexidade de Rede HTTPS** | Baixa (`std/httpclient`) | Altíssima (manual/libcurl) | **Baixa (`std/httpclient`)** |
| **GC Jitter em Partidas Rápidas** | Risco de pausa no cálculo | Zero GC | **Zero GC no motor** |

## Como Compilar
```powershell
.\build.bat
```

## Como Rodar o Benchmark Comparativo
```powershell
.\benchmark_comparison.exe
```

## Como Iniciar o Bot
```powershell
.\bot-lichess.exe
```
