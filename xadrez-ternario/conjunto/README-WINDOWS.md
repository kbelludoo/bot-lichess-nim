# Compilação e teste offline no Windows

O motor usa pipes Win32 no Windows e mantém o caminho POSIX no Linux. Execute na pasta `xadrez-ternario/conjunto`:

```powershell
nim c -d:release --mm:orc --passL:-Wl,--stack,16777216 -o:motor.exe motor_conjunto_livro.nim
.\motor.exe testes
nim c -d:release -d:fase3Include -o:test_uci_pipe.exe test_uci_pipe.nim
.\test_uci_pipe.exe
```

O linker GNU/MinGW precisa da reserva explícita de 16 MiB para a pilha do motor; com a reserva padrão, o teste nativo sofreu stack overflow. Não confundir compilação com instalação do bot.

Linux:

```sh
nim c -d:release -o:motor motor_conjunto_livro.nim
./motor testes
nim c -d:release -d:fase3Include -o:test_uci_pipe test_uci_pipe.nim
./test_uci_pipe
```

Verificação offline da alteração: 42/42 em cada build debug/release no Linux (Nim 2.4.4) e no Windows (Nim 2.4.2, reserva da pilha conforme acima); fixture UCI sintética com handshake, linha fragmentada/múltipla/5.000 bytes, timeout e EOF passou nos dois sistemas. O caminho padrão de Stockfish nas partidas ainda é específico do Linux. Não foram medidos Elo, partidas reais, rede ou pesos novos; não houve deploy.
