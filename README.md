# bot-lichess-nim ♟️

Bot de xadrez do Lichess escrito em **Nim puro**, jogando com uma
inteligência artificial **ternária** própria: os pesos dela valem só
-1, 0 ou +1 (1,58 bit por peso), ela nasceu ternária no treino e
nunca foi uma rede comum convertida.

## O que joga hoje

- **Conjunto de 4 redes ternárias G512** votando pela média simples,
  erro de **91,95 cp** no teste separado por partida.
- Motor forte em Nim com acumulador incremental, livro dos mestres,
  cache de melhores jogadas e 50 mil nós pensados por lance.
- Banco binário **MBVM-DB** lido em Nim puro (`mbvm_pure_nim.nim`),
  sem biblioteca externa.
- Mini IA especialista dentro do programa (`mini_ia.nim`), que só
  ajusta o próprio bot e guarda o que aprendeu em log legível.

Os pesos atuais estão na release
[v0.2.0](https://github.com/kbelludoo/bot-lichess-nim/releases/tag/v0.2.0).
Pesos, dataset e binários não entram no histórico do Git.

## Ciclo diário de aprendizado

Todo dia de madrugada o bot estuda: baixa as partidas novas dele no
Lichess, uma amostra pública grande de jogadores fortes, partidas
contra o Stockfish limitado em escada (hoje perto de Elo 2000) e
auto-jogo de cada rede contra si mesma. Meta de pelo menos 100 mil
posições novas por rodada, rotuladas pela NNUE pura do Stockfish
como professor externo. As candidatas retreinam nascendo ternárias
e só entram no bot se passarem nas duas provas combinadas: erro
menor que o conjunto atual e pelo menos 50% em 40 partidas pareadas
contra ele, zero lances ilegais.

O Stockfish entra só como professor e oponente externo, via UCI, em
processo separado. Nenhum código nem peso dele entra na nossa rede.

## Experimento quântico

Na branch `quantum-anf` fica o experimento de rodar uma operação da
rede ternária em computador quântico real da IBM: 94,53% de precisão
em 3 qubits, caindo com o tamanho do circuito (0% em 16 qubits).
Resultado negativo registrado com o mesmo cuidado que o positivo:
a arquitetura atual ainda não é competitiva nesse hardware.

## Onde fica cada coisa

- `xadrez-ternario/` — a IA ternária: código, relatórios de cada
  fase, teste de formatos de conta e o estado atual em linguagem
  simples (`xadrez-ternario/ESTADO-ATUAL.md`).
- `bot.nim`, `main.nim`, `engine.nim` — o bot que fala com o Lichess.
- `mini_ia.nim` — a mini IA especialista deste programa.

## Como compilar

```powershell
.\build.bat
```

## Como iniciar o bot

```powershell
.\bot-lichess.exe
```

O token do Lichess nunca vai para o repositório: ele é lido do
ambiente ou de configuração local fora do Git.

## Mini IA especialista neste programa

Este programa tem uma mini IA dentro dele (`mini_ia.nim`),
especialista somente nele: não conversa, não sabe do mundo e não
muda nenhuma regra do programa. Ela lê medidas internas e ajusta a
espera antes de reconectar o stream de eventos (não mexe em força
de jogo), dentro do limite 5000..60000 ms. Pesos ternários -1/0/+1,
inferência por soma/subtração e aprendizado com o resultado do
ajuste. Cada aprendizado anexa uma linha legível em `mini_ia.log`;
ao abrir, a mini IA relê o log e retoma os pesos.
