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

## Mini IA especialista neste programa

Este programa tem uma mini IA dentro dele (`mini_ia.nim`), especialista somente nele: nao conversa, nao sabe do mundo e nao muda nenhuma regra do programa. Ela le medidas internas e ajusta a espera antes de reconectar o stream de eventos (nao mexe em forca de jogo), dentro do limite 5000..60000 ms (padrao 10000 sem dados, comportamento atual preservado). Pesos ternarios -1/0/+1 (1,58 bit, empacotados 5 por byte), inferencia por soma/subtracao e aprendizado com o resultado do ajuste (`registrarResultado`). Teste: `nim c --mm:orc -d:release -r testar_mini_ia.nim`.

**Log da mini IA:** cada aprendizado anexa uma linha legível em
`mini_ia.log` (caminho parametrizável em `novaMiniIa*(caminhoLog)`):
`ts=<epoch> entradas=<csv> ajuste=<saida> resultado=bom|ruim pesos=<hex ternário>`.
Ao abrir, a mini IA relê o log e retoma os pesos da última linha
válida, sem perder o que coletou; apagar o arquivo zera o aprendizado.
**Aprendizado ligado no loop:** a cada reconexão do stream de eventos, o resultado real da conexão (bom = HTTP 200 com dados e sem exceção, ruim = erro HTTP, exceção ou fechamento sem dados) alimenta `registrarResultado` com as medidas do ciclo anterior (erros recentes, latência monotônica da conexão, partidas ativas, conexões estáveis), gravando no `mini_ia.log` em produção — sem tocar força de jogo.
