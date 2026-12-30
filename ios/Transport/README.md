# Transporte SSH e SFTP para iOS

Pacote Go que leva bytes entre o app e uma Máquina. Usa `golang.org/x/crypto/ssh` v0.62.0
e `github.com/pkg/sftp` v1.13.13, as duas corrigidas. O gomobile o transforma em
interface para Swift. O uso por Swift, os códigos de erro e o mapa de testes estão
em [contracts/Transport](../../contracts/Transport/README.md).

## Preparar e testar

Linux, usuário comum com um grupo suplementar, Go da versão em `go.mod`, compilador C,
JDK 21, `patch`, Python 3 e o OpenSSH (`/usr/sbin/sshd` e `sftp-server`). Na pasta
`ios/Transport`:

```sh
bash prepare.sh                       # antes de qualquer comando go
../../gradlew -p fixture installDist  # servidor falso de Tailscale SSH do repositório
go test -race .
python3 mutations.py                  # ou só alguns: mutations.py TestResolve
bash interface.sh                     # --write para aceitar uma mudança de interface
```

`mutations.py --build` só compila os mutantes. Um que não compila é erro do verificador (saída 2),
nunca defeito detectado. Os binários vão para `TMPDIR`: use disco se `/tmp` ficar na memória.

No Mac, `ios/Scripts/transport.sh` faz o framework. Baixa o Go de `go.mod` com SHA-256 fixo, instala o
`gomobile` e o `gobind` de `go.mod` e guarda tudo na pasta da execução. Veja
[contracts/App](../../contracts/App/README.md#transporte-e-servidor-de-teste).

## Servidor de teste do app

`testserver` é um servidor SSH com respostas inventadas. Escuta só em 127.0.0.1, em portas que o sistema
escolhe, com chaves que só existem na memória. O shell repete o que recebe, e um Ctrl-D o encerra sem encerrar
a conexão. Não roda comando algum nem usa o SSH do computador. Imprime
as portas em JSON e termina ao receber EOF da execução que mantém sua entrada aberta.

A porta `shell` tem um terminal inventado, em `testserver/shell.go`, que responde a poucas palavras. As outras
devolvem o que recebem.

`NewTestConnection`, em `testserver.go`, leva a uma dessas portas. Só existe com a marca `tailtermtest`.
`NewConnection` não muda: continua só com IP literal e porta 22.

```sh
go test -race -tags tailtermtest -run '^TestTestServer$' .
```

### Consulta de Máquinas

Toda porta responde a `tailscale status --json`, só este comando exato e só sem terminal. Qualquer outro
comando, ou este com terminal, é recusado. A resposta é `testserver/status.json`, com a chave de host que
a própria conexão apresentou: `acorn` como a própria Máquina e `pine`, `elm`, `birch`, `cedar`, `maple` e `willow`
como as outras. `DirectoryTests` lê a mesma amostra. Na porta `changing`, que troca de chave depois da
primeira conexão, a lista traz a chave nova.

| Porta | Na consulta |
| --- | --- |
| `open` e as demais que entram | resposta certa, saída 0 |
| `approval`, com `grant` ou `deny` | pede Aprovação antes. Concedida, responde. Negada, recusa o login |
| `status-mismatch` | lista `pine`, no lugar da Máquina da porta `open`, com uma chave que essa porta não apresenta |
| `status-drop-before` | aceita o comando e derruba a conexão sem responder |
| `status-drop-during` | manda metade do JSON e derruba a conexão |
| `status-drop-after` | manda a resposta inteira com saída 0 e derruba a conexão quando o canal fecha |
| `status-exit` | resposta inteira, saída 1 |
| `status-cut` | metade do JSON, saída 0 |
| `status-silent` | aceita o comando e nunca responde |

A porta `sessions` não fala SSH: recebe um byte e o devolve quando há exatamente esse número de sessões
SSH abertas no servidor. Os testes esperam por ela em vez de esperar tempo.

## Bibliotecas corrigidas

`third_party/sftp` e `third_party/crypto` guardam a origem, a licença BSD e o patch de cada uma. `prepare.sh`
baixa o módulo, confere a soma do Go, o SHA-256 do arquivo, a licença e a árvore já corrigida, e só então
a grava em `build/`. Se algo mudar, ele para, e sem `build/sftp` e `build/crypto` o Go não compila.

O patch do SSH acrescenta um campo: em cada pedido recebido num canal, `After` diz qual pedido nosso a Máquina
já tinha aceitado. A biblioteca entrega aceites e pedidos em filas separadas, e sem isso a ordem entre o aceite do
comando e o status se perde. Nada muda em chaves, cifras ou login. Atualizar a biblioteca, inclusive por falha de
segurança, exige trocar `go.mod` e `ORIGIN` e conferir se o patch ainda se aplica.

O patch do SFTP acrescenta a presença de cada atributo (grupo ausente é diferente de grupo 0),
a criação com permissão no próprio pedido e a remoção que nunca tenta apagar pasta.
Também abandona, no cancelamento, a espera por uma leitura ou um fechamento já enviados, e confere cada resposta
contra o seu pedido em `checkReply`, por onde passam todas as que respondem a um pedido numerado. VERSION é
conferida em `recvVersion`. Sem isso, a biblioteca lê STATUS OK como sucesso onde devia vir dado, repete para sempre uma
leitura ou listagem vazia, corta em silêncio dados além do pedido e aceita um status truncado.

Acima de 32 KiB por chamada, a leitura da biblioteca trata resposta curta como fim do arquivo
e perde bytes sem erro. Por isso `files.go` mantém sua própria janela de blocos de 32 KiB.

## Em aberto

- `CreateStaging` cuja conexão, ou cujo SFTP, acaba depois de a Máquina criar o arquivo e antes de a chamada voltar: o
  handle é fechado aqui, mas o arquivo vazio pode ficar na Máquina. Quem chama recebe o erro e sabe o nome que pediu. A
  fatia Salvar decide quando o remover.

## Arquivos

| Arquivo | Conteúdo |
| --- | --- |
| `connection.go` | TCP, login, pergunta sobre a identidade, avisos, prova de vida e fim |
| `hostkeys.go` | Ordem dos algoritmos pelas identidades aceitas |
| `channel.go` | Terminal, comando e canal para 127.0.0.1 |
| `files.go` | Pastas, links, temporário, envio e download |
| `codes.go` | Todos os códigos de erro |
| `replies_test.go` | Cada resposta possível a cada pedido, e o que conta como sucesso |
| `testserver.go`, `testserver/` | Só para teste: o servidor do app e a entrada que leva a ele |
| `harness_test.go` | Servidor SSH em memória, com `sftp-server` e defeitos escolhidos |
