# Transporte

Interface entre Swift e o pacote Go de [ios/Transport](../../ios/Transport/README.md).
[Transport.objc.h](Transport.objc.h) é o cabeçalho gerado pelo gomobile, e o CI recusa
diferença. Quem consome é Access (login), Shell, Files, RemoteSave e PrivateRoute. Nenhuma
tela usa este pacote diretamente. O job do Mac compila o framework e o usa no simulador, pela ponte
[ios/Packages/TransportBridge](../../ios/Packages/TransportBridge). Nada foi usado em aparelho.

## Uso

Não há callback. Quem chama busca eventos e saída, e toda espera termina com `close()`.
As chamadas que esperam a rede bloqueiam a linha de execução: não usar a principal nem
as do conjunto cooperativo do Swift. Construir somente `TransportConnection`, com
`TransportNewConnection`. Os outros objetos vêm dela.

1. `TransportNewConnection(endereço, forwardPort)`. O endereço é um IP literal que Access já
   filtrou. Um nome é recusado, sem consulta DNS. A porta SSH é 22. `forwardPort` 0 serve
   a Sessão e Arquivos. Outro valor serve só à Tela remota.
2. `preferHostKey(blob)` para cada identidade aceita, na ordem de preferência. Só ordena os
   algoritmos. Não aceita nada.
3. `connect()` abre o TCP e não envia byte. Access disputa endereços aqui (R02).
4. `login(user)` e depois `next()` em laço:
   - `hostKey`: responder com `answer(question, trusted)`. Sem resposta em 5 min (31 min de proteção externa com `seedQuery()` antes de conectar, para Access aplicar os 30 min desde a entrega), ou em 5 s
     na renegociação, a conexão fecha. O tempo da pergunta não conta nos 30 s de rede.
     Se a conexão cai com a pergunta aberta, `ended` chega com `dropped`, e `answer` falha com essa causa.
   - `banner`: texto da Máquina, na ordem. Access procura nele a URL de Aprovação.
   - `loggedIn`: os canais podem ser abertos.
   - `ended`: a causa em `code`, retida.

   Manter `next()` em laço até `ended`, porque a pergunta da renegociação chega por ele.
5. `openTerminal`, `run`, `openFiles`, ou `openLoopback` quando há `forwardPort`.
   Para cancelar uma abertura SFTP isoladamente, criar `fileOpening()`, chamar `start()` uma vez
   e usar `cancel()` nessa abertura. A conexão e os outros canais seguem disponíveis.

`probe()` prova vida na retomada. O transporte também prova sozinho, a cada 15 s, e encerra após
10 s sem nenhum byte recebido.

Durante a pergunta sobre a identidade, a biblioteca do SSH não lê a conexão. O transporte lê por ela e guarda o que
chegar, até 64 KiB. Assim percebe na hora um encerramento ou uma recusa do TCP. Ao chegar a 64 KiB a conexão termina com
`dropped`: dali em diante o fim não seria percebido. Isso vale mesmo que o sim chegue no mesmo instante. Nessa fase, `probe` não usa a rede: responde `wrongState` com a
conexão de pé e a causa depois do fim. Access pergunta isso antes de gravar a resposta. A Máquina também pode fechar por conta
própria: o OpenSSH, por padrão, espera 2 min pelo login.

Da pergunta ao fim do login, uma rede que só silencia é percebida pelo próprio TCP, e a conexão termina com `dropped` em
cerca de 25 s. São duas sondas, após 15 e 20 s sem tráfego, e o mesmo prazo para bytes enviados que ninguém confirma. O
sistema da Máquina responde às sondas sozinho: uma Aprovação que demora, com a Máquina viva, não é encerrada antes dos
36 min. Depois do login valem as provas de vida do SSH. Limite: um prazo de quem chama que vença antes desses 25 s, como
os 30 s da consulta à Seed ou da Tela remota já em parte gastos, decide primeiro. O prazo dos bytes sem confirmação usa
`TCP_USER_TIMEOUT` no Linux, medido, e `TCP_RXT_CONNDROPTIME` nos sistemas da Apple, só compilado.

O login oferece somente `none`. O transporte guarda a chave aceita apenas na memória daquela
conexão. Na renegociação:

- **Mesma chave:** a assinatura é conferida e a chave é comparada com a aceita. Não há nova pergunta.
- **Chave diferente:** chega um evento `hostKey` com `rekey`, para Access registrar a divergência,
  e a conexão encerra sempre, mesmo que a resposta seja confiar. Uma troca legítima exige reconectar.

O transporte não percebe que a confiança foi retirada depois do aceite. Se ela for retirada com a conexão
aberta, quem chama encerra a conexão com `close()`. Access precisa de teste para isso.

## Códigos

O texto de cada erro é exatamente um destes códigos. O texto da Máquina não atravessa a
interface, salvo os avisos e a saída, que são dados.

| Código | Sentido | Em Swift |
| --- | --- | --- |
| `unreachable` | Sem TCP ou sem chave em 30 s | `AccessError.unreachable` ou `vpnOff`, conforme a rota |
| `hostKeyRefused`, `hostKeyUnanswered` | Quem chama recusou ou não respondeu | A causa que Access já registrou |
| `hostKeyChanged` | Outra chave na renegociação | `hostKeyMismatch` |
| `loginRefused` | A Máquina respondeu não a `none` | `loginRefused`, `policyDenied`, `unknownLoginUser` ou `approvalDenied`, pelos avisos |
| `loginTimeout` | Login retido por 36 min | `approvalExpired` |
| `dropped`, `flooded`, `internal` | Queda, avisos demais ou defeito local | `dropped`, salvo o caso abaixo |
| `closed` | Fechado por quem chamou | `cancelled` |
| `forwardingDenied` | Política ou configuração | `ForwardError.forwardingDenied` |
| `forwardingUnsupported` | Tipo de canal desconhecido | `ForwardError.unsupported` |
| `portRefused` | Código 2 do SSH mais um texto conhecido do OpenSSH ou do Tailscale | `ForwardError.portRefused` |
| `targetConnectFailed` | Qualquer outra recusa | `ForwardError.targetConnectFailed` |
| `channelRefused`, `commandRefused` | O comando não rodou | `AccessError` ou `FileError.failed` |
| `eof` | `write` ou `resize` num canal que a Máquina encerrou, ou `openTerminal` cujo canal ela fechou sem responder ao comando ou ao shell, com a conexão viva. Se a conexão acabou, vem a causa dela | `AccessError.channelEnded` |
| `filesUnavailable` | Sem SFTP | `sftpUnavailable` |
| `missing`, `permission`, `notFile`, `tooManyLinks`, `fileFailed` | Resposta sobre um arquivo | `FileError` |
| `invalidArgument`, `wrongState` | Uso incorreto. Nada foi enviado | Defeito do chamador |

O Tailscale nega uma Aprovação com um aviso e fecha, sem responder à autenticação. O transporte
entrega esse aviso e depois `dropped`. Access distingue a negação da queda pelo aviso recebido.

O fim de um canal vem em `Output.end`: `exited` com `status`, `signal`, `eof` ou um código
acima. Depois de `run`, só `exited`, `channelRefused` e `commandRefused` são conclusivos. Qualquer outro
fim, inclusive fechar o canal, significa que o comando pode ter rodado. `exited` exige um único status bem formado
e nenhum sinal, recebidos depois de a Máquina aceitar o comando. Status e sinal juntos dão `signal`, em qualquer ordem.
Dois status, mesmo iguais, ou um malformado, inclusive um que peça resposta (RFC 4254, seção 6.10), dão `eof`.

Um status ou sinal que chega antes do aceite não fala de comando algum. O fim é `eof`, mesmo que outro status chegue
depois do aceite. O que chega depois de a Máquina fechar o canal é ignorado. O terminal segue as mesmas regras. Limite:
um aceite falso, enviado logo depois do pedido e antes de a Máquina o ler, é igual a um verdadeiro.

Um `run` aceito pela Máquina pode ter rodado mesmo que a conexão acabe antes de o transporte começar a
acompanhá-lo. O fim traz então a causa da conexão, nunca `exited`, `eof` ou uma recusa. Quem salva
conserva a pendência e segue R16.

O mesmo vale para `openTerminal`: só `channelRefused` diz que o comando não rodou. Em `eof`, ou na causa da conexão, ele
pode ter rodado.

Fechar um terminal ou comando esvazia a fila na hora. O que a Máquina ainda enviar até saber do fechamento é
descartado ao chegar, com a conexão viva.

Cada download começa com um pedido de até 32 KiB. Com o tamanho conhecido, a janela segue
a regra do Android. Para cada bloco, multiplica-se o número de leituras em voo no envio
(incluindo a própria) por 2 s divididos pelo tempo da leitura. Arredonda-se para baixo e
limita-se o resultado a 1–16. Uma leitura sem tempo decorrido permite 16. A janela é
recalculada na ordem do arquivo, e, se encolher, os pedidos já enviados seguem em voo
enquanto a fila baixa até permitir novos pedidos. Uma resposta curta é completada no
mesmo bloco antes de entregar o próximo, mesmo que este já tenha chegado. Com tamanho
desconhecido ou depois do tamanho informado, pede-se um bloco por vez.

Só `ended` sem erro confirma um download completo: a Máquina declarou o fim, todos os bytes até ele foram entregues e
ao menos um bloco pedido depois dele também veio vazio. Esse fim vale ainda que o arquivo tenha encolhido.
Qualquer outra resposta a uma leitura é erro, sem dados junto e sem
repetição automática. Um fim seguido de bytes num bloco posterior também é erro, `fileFailed`, pare esse bloco no que parar.
Quem chama descarta os pedaços já recebidos. Uma leitura incompleta não muda a versão base do Editor
nem resolve um salvamento incerto.

Fechar um download encerra na hora suas leituras e libera seus blocos, mesmo que quem chama guarde o objeto, a Máquina
nunca responda ou a conexão já tenha terminado. Um erro de `next` também fecha o download. O SFTP não cancela um pedido já enviado. Por download fechado, a Máquina ainda pode enviar até 16
respostas de 32 KiB, descartadas ao chegar, e resta aqui um registro pequeno, sem dados, por pedido sem resposta: no
máximo 16 leituras e o fechamento do arquivo. O registro sai com a resposta ou com o fim do SFTP. A conexão, os outros
downloads e as listagens continuam. Cada novo download volta a começar com um pedido.

Limite: fechar não interrompe um pedido que ainda está sendo escrito. Se a Máquina para de ler o SFTP e esgota a janela
do SSH, mas responde à prova de vida, essa leitura e as que esperam a vez de escrever conservam cada uma seu bloco de
32 KiB, no máximo 16, e as outras chamadas do mesmo SFTP também esperam. Isso termina quando a Máquina volta a ler ou a conexão acaba. Quem chama sai com `close()`
na conexão. Fechar só `TransportFiles` devolve as chamadas, mas não solta essa escrita.

## Respostas do SFTP

Toda resposta a um pedido numerado é conferida contra ele num só ponto, `checkReply`, na biblioteca corrigida. VERSION,
que não responde a pedido numerado, é conferida em `recvVersion`. Conta como sucesso apenas o que está
na segunda coluna, inteiro, bem formado e sem bytes sobrando.

| Operação | Resposta que conta como sucesso | Resultado das demais | Testes |
| --- | --- | --- | --- |
| Iniciar o SFTP (`openFiles`) | VERSION 3 bem formada | `filesUnavailable` | `TestReplies/start` |
| Abrir para ler, escrever ou criar | HANDLE de 1 a 256 bytes | Erro comum | `TestReplies/open-read`, `/open-write`, `/create`, `/handle-longest` |
| Ler um bloco (`next`) | DATA com 1 byte até o tamanho pedido. O bloco repete o pedido do que falta. STATUS EOF é o fim | Erro comum | `TestDownloadReplies`, `TestDownload` |
| Terminar o download | STATUS EOF, e só EOF sem bytes nos blocos pedidos depois dele, que são ao menos um | Bytes depois do fim, mesmo com outro STATUS a seguir: `fileFailed`. Outra resposta: erro comum | `TestEndBeforeData`, `TestEndAfterGrowth`, `TestDownloadReplies/*/real-end` |
| `stat`, `lstat` e fstat | ATTRS | Erro comum | `TestReplies/stat`, `/lstat`, `/open-read-fstat`, `/finish-fstat` |
| Abrir uma pasta | HANDLE de 1 a 256 bytes | Erro comum | `TestReplies/list-open` |
| Ler uma pasta (`list`) | NAME com ao menos uma entrada, até STATUS EOF. Nome vazio ou com `/` é erro | Erro comum, sem lista parcial. NAME sem entradas é `fileFailed` | `TestReplies/list-read`, `/list` |
| `realPath` | NAME com um caminho absoluto | Erro comum | `TestReplies/realpath` |
| `readLink`, e os links de `resolve` | NAME com um destino não vazio | Erro comum | `TestReplies/readlink`, `/resolve-readlink`, `/resolve-lstat` |
| Escrever um bloco | STATUS OK | Erro comum | `TestReplies/write` |
| Ajustar grupo e modo | STATUS OK. O grupo é relido antes do conteúdo. O modo e o grupo finais vêm nos atributos devolvidos, para quem chama comparar | Erro comum | `TestReplies/adjust`, `TestStagingFaults` |
| Fechar em `finish` e `checkWritable` | STATUS OK | Erro comum | `TestReplies/finish-close`, `/check-close` |
| Fechar depois de baixar, listar ou abandonar | Não muda o resultado, que já estava decidido | Ignorado | |
| `remove` | STATUS OK | Erro comum | `TestReplies/remove` |

"Erro comum" quer dizer, sem nenhum valor junto:

- STATUS de arquivo ausente é `missing` e de permissão é `permission`, se bem formados.
- Qualquer outro STATUS é `fileFailed`, inclusive OK onde se esperava dado e EOF onde não há fim.
- Tipo inesperado, resposta vazia, cortada, com bytes sobrando ou maior que o pedido é `fileFailed`.
- Id desconhecido ou repetido, ou pacote cortado, encerra o SFTP: já não se sabe a que pedido cada resposta pertence. As
  chamadas em curso terminam em `filesUnavailable`, ou na causa da conexão, se ela caiu.

O protocolo não permite perceber tudo. Nestes casos a resposta é igual a uma correta:

- **Ids trocados** entre dois pedidos do mesmo tipo em curso.
- **Fim falso com o resto do arquivo no mesmo bloco.** O transporte pede em posições múltiplas de 32 KiB e, onde quer que
  o fim venha, pede ao menos o bloco seguinte. Se ele tiver bytes, o fim era falso. Se vier vazio, o que faltou, se
  faltou, está entre o fim declarado e o início do bloco seguinte: no máximo 32 KiB. As mesmas respostas vêm de um arquivo
  que terminava ali. Pedir de novo na posição do fim não decide: bytes ali também vêm de um arquivo que cresceu depois,
  como um log em uso.
- **Fim falso repetido** em todo pedido posterior.

Quem precisa de mais certeza, como a versão base do Editor, compara o total recebido com o tamanho de um `stat` feito
depois do fim. Diferença significa que o arquivo mudou ou que faltam bytes.

## Onde o salvamento foi cortado

O transporte oferece as peças do ADR 0002: `resolve`, `checkWritable`, `createStaging`
(exclusivo, 0600 no pedido), `finish` (grupo conferido antes do conteúdo, blocos de 32 KiB,
modo, atributos finais e fechamento), `run` e `remove`.

Ficam com RemoteSave e Editor: o nome do temporário, o script com trava, comparação
e `mv`, o sentido dos status 40, 41 e 42, o limite de 1 MiB e de 30 s, a decisão de conflito, o rascunho, a marca de
publicação e a verificação posterior. O script existe aqui só em `testdata`, como chamador de teste.

Também ficam fora: a URL de Aprovação (Access), a conferência das identidades (Machines e Access), a filtragem
de endereços e o limite de cada download.

## Testes

| Requisito | Testes no Linux |
| --- | --- |
| R02, T06 (parte) | `TestAddress`, `TestUnreachable`, `TestOrder` |
| R06, T10, T11 | `TestHostKeyDecision`, `TestDropDuringQuestion`, `TestSilentLogin`, `TestPreferredHostKey`, `TestTailscaleFake/untrusted`, `/no-fallback`, `/rekey-*` |
| R07, T12, T13 (parte) | `TestBanners`, `TestTailscaleFake/held-*` |
| R08, R10 (parte) | `TestRun`, `TestCloseEmptiesQueue`, `TestTerminalOutcome`, `TestDropKeepsOutput`, `TestTailscaleFake/terminal*`, `TestOpenSSH`, `TestSilence` |
| R14 (parte) | `TestDownloadWindowRate`, `TestAdaptiveDownload`, `TestAdaptiveDownloadShortReply`, `TestDownload`, `TestDownloadReplies`, `TestEndBeforeData`, `TestEndAfterGrowth`, `TestWindow`, `TestCancelRepeatedly`, `TestCloseFreesBlocks`, `TestOpenDownloadAtTheEnd` |
| Respostas do SFTP | `TestReplies` e a tabela acima |
| R15, T25 a T27 (parte) | `TestStagingPackets`, `TestStagingFaults`, `TestStagingCloseAfterEnd`, `TestCreateStagingTooLate`, `TestResolve`, `TestCompetingSaves`, `TestLockAndVersion`, `TestOpenSSHSave` |
| R16, T28, T29 (parte) | `TestLostReply`, `TestCommandOutcome`, `TestContradictoryEnds`, `TestEndOutOfPlace`, `TestFiles` |
| R20, T40 (parte) | `TestForwardingRefusals`, `TestLoopbackOnly`, `TestOpenSSHForwarding` |
| Fim e recursos | `TestManyRequests`, `TestEndBeforeFollowing`, `TestEndOnAcceptance`, `TestEveryPendingRequest`, `TestCloseRepeatedly`, `TestCloseWaits`, `TestTailscaleFake/repeat`, `TestPanic` |

Correspondência com os testes do Android que exercitam o transporte:

| Android | Aqui |
| --- | --- |
| `SshSessionConnectorTest`: `refusedLoginTriesNoOtherAuthMethod`, `decliningTheHostKeyPreventsTheLogin` | `TestTailscaleFake/no-fallback`, `TestHostKeyDecision/refused` |
| `terminalAdvertises256ColoursAndTruecolor`, `windowSizeChangesReachTheServer`, `remoteExitClosesWithItsStatus` | `TestTailscaleFake/terminal` |
| `aMachineFloodingOutputIsHeldBackUntilItIsRead`, `commandReportsANonZeroExitStatus` | `TestRun` |
| `outputAlreadyReceivedSurvivesADropWhileTheReaderIsBehind` | `TestDropKeepsOutput` |
| `CheckModeApprovalTest`, só a parte de rede | `TestTailscaleFake/held-*` |
| `RemoteFilesDownloadTest.shortRepliesBeforeEofLeaveNoGapsBetweenPendingReads` | `TestDownload/short*` |
| `RemoteFilesPipeliningTest.theChunksOfATextAreReadSeveralAtATimeAndKeptInOrder` | `TestWindow`, `TestDownload` |
| `RemoteFilesTest.aConnectionDroppedDuringTheDownloadIsDisconnectedAndLeavesNoCachedFile` | `TestEveryPendingRequest/sftp:05-dropped`, sem a parte do cache |

## Ponte em Swift

`TransportBridge` implementa `SSHDialer` e os protocolos de [Access](../Access/README.md) com um objeto para cada
classe gerada. Só converte tipos. Um código, evento ou tipo de arquivo que o contrato não tem vira `internal`.
Na compilação de teste, uma chamada que bloqueia a linha principal ou o conjunto cooperativo para o app.

| O que se prova | Teste |
| --- | --- |
| Conversão de cada código, evento, fim e atributo | `ValuesTests`, no Linux |
| Terminal nos dois sentidos, resto em ordem e fim retido | `testTerminalCarriesBytesBothWaysAndTheEndIsKept` |
| Recusa da identidade antes do login | `testRefusedIdentityEndsBeforeLogin` |
| Avisos em ordem e login recusado | `testLoginRefusalAndItsBannerArriveInOrder` |
| Aprovação que espera sem prender outra conexão | `testApprovalWaitsWithoutHoldingOtherCalls` |
| 100 ciclos de abrir e cancelar em quatro fases, sem objeto, soquete ou memória a mais | `testHundredCyclesOfOpenAndCancelLeaveNothingBehind` |
| Só IP literal e porta 22 na entrada do produto | `testProductDialerTakesOnlyLiterals` |

## Aceite pendente

- Mac: rodar o script de salvamento no shell BSD.
- Aparelho: rede móvel, suspensão, retomada e memória.
- Tailscale SSH real: Aprovação, políticas e encaminhamento (T41, T42). O texto de porta recusada
  vem do código do Tailscale v1.106.4 e não foi visto em execução.
