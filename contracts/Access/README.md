# Acesso

Pacote [ios/Packages/Access](../../ios/Packages/Access): o login único de Sessão, Arquivos, Tela
remota e da consulta às Seeds. Sem telas, sem disco e sem rede própria: resolvedor, rotas, relógio,
transporte e confiança entram por injeção. Nenhum ID tem aceite de porte.

## Consumo

`connect` devolve um `AuthenticatedLink` ou lança uma causa de `AccessError`. Cancelar a tarefa
encerra a tentativa em qualquer fase. Quem recebe o enlace o fecha.

| Quem | Finalidade | O que abre |
| --- | --- | --- |
| Shell | `.session` | `openPTY(command:columns:rows:)` → `PTYChannel` |
| FileBrowser, RemoteSave | `.files` | `openFiles()` → `FileChannels`, com SFTP e `run` na mesma conexão |
| PrivateRoute | `.remoteScreen(port:)` | `openLoopback()` → `LoopbackChannel`, uma vez |

- O enlace recusa canal de outra finalidade com `wrongPurpose`, sem enviar nada.
- `read()` entrega a saída na ordem e depois o fim, que se repete. Devolve `nil` só quando a tarefa
  que lia foi cancelada, e nada se perde: a próxima leitura recebe o dado. Um leitor por vez.
- `write` volta quando os bytes cabem na janela da Máquina. As chamadas saem na ordem. Cancelar a
  tarefa larga a espera em qualquer fase, e os bytes ainda podem sair.
- `channelEnded`, em `write` e `resize`, diz que a Máquina encerrou aquele canal. Em `openPTY`, que ela
  o fechou sem responder, e o comando pode ter rodado: só `channelRefused` diz que não. O enlace continua
  usável, e a causa do fim do canal vem por `read()`. Não é queda.
- `end()` devolve o fim retido do enlace, também a quem chega tarde. `nil` só se a tarefa que
  observava foi cancelada. `close()` volta quando tudo foi liberado e pode se repetir.
- `ChannelEnd.exited` e `.refused` são os únicos fins conclusivos de um comando. Status de saída
  não confirma gravação: isso é de RemoteSave (R16).
- `epoch`, `machine` e `key` do enlace servem a Drafts e a RemoteSave.

**Shell.** Em `transmitNext`, `whenReady` espera o `write` anterior terminar e `send` começa um novo.
Há no máximo um bloco em voo. `stdout` e `stderr` chegam por um só leitor, em até 64 KiB: dividir
em 4096 bytes antes de `offer`. `.lost(.hostKeyMismatch)` vira o fim de identidade trocada.

**FileBrowser.** `realPath`, `list`, `readLink`, `attributes(followingLinks:)`, `end` e `close`
correspondem a `RemoteFiles`. `end()` avisa também a visita ociosa.

### A janela

`AccessUI` é a janela de origem. `scene` é um UUID novo a cada abertura de janela, o mesmo que Machines
exige. `confirm` e `confirmSeed` só devolvem `true` depois de um toque explícito. Se a tarefa da
pergunta for cancelada, a folha fecha e a resposta não conta. Janela que fecha cancela a tarefa do
`connect` em vez de responder `false`, que é recusa e vale para todos os que esperam a mesma chave.
`approval` e `progress` só avisam. O aviso de Aprovação acaba quando `connect` ou `status` retorna: um
aviso que ainda esperava a vez não chega depois disso (`aWaitingPageNeverComesAfterTheEnd`).

- **Uma `AccessUI` por tentativa.** `connect` não devolve o `AttemptID`: a tentativa se reconhece pelo
  objeto que a recebeu.
- **Guardar a janela entregue em `ui`.** `decidingElsewhere` traz só a `scene`. A composição guarda qual
  janela deu cada `scene`, para oferecer "Mostrar". Se quem perguntava sai, o aviso chega de novo com a
  `scene` de quem pergunta agora.
- **Janela fechada durante a pergunta da primeira Seed.** A dona cancela a busca por identificador e cena. Não há transferência da pergunta.

### Testes de quem consome

O produto `AccessTesting` traz `TestAccess`, com os enlaces reais sobre um `FakeTransport` em memória,
e `TestUI`. Só alvos de teste podem depender dele. Ele usa `@testable import` e não compila em Release.

```swift
var script = FakeTransport.Script()
script.terminal = { channel in channel.send("$ "); channel.finish(.exited(0)) }
let access = TestAccess(FakeTransport(script))
let link = try await access.connect(target, purpose: .session, ui: TestUI())
```

`FakeConnection` permite, a qualquer momento, `end(.dropped)`, `present(FakeKey.b, rekey: true)` e
`banner(…)`. `FakeFiles` guarda a árvore da Máquina.

## Ponte com o transporte

`SSHDialer`, `SSHConnection`, `SSHChannel`, `SSHFiles`, `SSHDownload` e `SSHStaging`, em
[Transport.swift](../../ios/Packages/Access/Sources/Access/Transport.swift), têm um método para cada um
de [Transport.objc.h](../Transport/Transport.objc.h). O adaptador em Swift só converte tipos:

- `NSData` em `[UInt8]`, e `Has…` falso em `nil`.
- O texto do `NSError` em `SSHCode(rawValue:)`. Texto desconhecido vira `.internal`. Numa operação,
  Access não toma esse código por fim da conexão: pergunta a ela com `probe`. Se está viva, só a operação
  falhou (`channelEnded`, ou `FileChannelError.failed` em Arquivos).
- Os textos dos erros de Go e `SSHCode` são o mesmo conjunto: `everyCodeOfTheTransportIsKnown` compara
  com `codes.go` e com a tabela do contrato do transporte.
- `Output.end`: `exited`, `signal` e `eof` têm caso próprio. Qualquer outro é `.ended(código)`.
- As chamadas bloqueiam. Access já as tira da linha principal e do conjunto cooperativo. A exceção é `probe` até o sim à
  chave: ele só informa o estado, e a conferência antes de cada efeito o chama de onde estiver. A ponte exige thread
  própria para `probe` só depois do sim (`aProbeNeedsAThreadOfItsOwnOnlyAfterTheYes`).

Quem adapta **não** implementa `SSHAdapter`: o de produção, `TransportLogin`, está no pacote, disputa os
endereços e segue os eventos. Os tipos gerados se chamam `Transport…`, por isso os daqui não.

## O que Access decide

- **Quem é discado.** O `MachineID` inteiro. Uma Seed digitada pelo nome curto que Machines já vinculou a um DNS
  completo é discada por ele (`theFullNameIsDialledOnceItIsKnown`). A confiança continua na entrada digitada.
- **Endereços.** Um literal nunca vai ao resolvedor. Um nome é resolvido uma vez, em até 30 s. Só os
  endereços da tailnet são discados, em ordem, a cada 250 ms ou antes por falha. Os perdedores fecham
  antes do primeiro byte de SSH, e depois dele não há outro endereço. A porta 22 é do transporte.
- **Prazos.** Mais 30 s até a primeira chave. O tempo da pessoa não conta. Na consulta à Seed, 30 s
  cobrem resolução, SSH, conferência, comando e publicação. Pergunta e Aprovação pausam esse prazo. Na Tela remota cada TCP tem até 15 s.
  [PrivateRoute](../PrivateRoute/README.md) aplica um único teto externo de 30 s até o fim da
  negociação RFB, substituindo nessa visita os dois alarmes de nome e primeira chave.
  Para isso recebe o relógio de Access e o início e fim da espera de Aprovação
  diretamente do login. No resto, os prazos são os do transporte.
- **VPN desligada** só com ausência de rota observada e sem que a Máquina tenha apresentado chave.
- **Pergunta.** Uma por Máquina, época e chave. Se a janela que perguntou sai, a próxima pergunta. A
  resposta é gravada por Machines antes de seguir para o login. Falha ao gravar encerra sem login.
  O transporte percebe a queda com a pergunta aberta: a folha fecha e a resposta não grava nada.
  A resposta de uma tentativa que já acabou também não vale para as outras janelas: a próxima é perguntada.
- **Aprovação.** A primeira URL válida sai na hora. Na consulta, há uma única página por busca. Nos demais logins, outra URL diferente só aparece se o login seguir retido por
  1 s. Aviso anterior à chave não é lido. Uma janela lenta, ou que nunca volta, não atrasa login nenhum:
  `progress` e `approval` são chamados em ordem, numa thread fora da principal e das tarefas do Swift.
- **Recusas do Tailscale.** Ele escreve um aviso e fecha, sem recusar o login. São reconhecidos só os
  textos inteiros da v1.106.4
  ([tailssh.go](https://github.com/tailscale/tailscale/blob/v1.106.4/ssh/tailssh/tailssh.go)).
  Qualquer outro, inclusive o texto livre de uma regra, é ignorado, e o fim vira `dropped`.

| Aviso ou fim | Sem Aprovação pedida | Com Aprovação pedida |
| --- | --- | --- |
| `tailnet policy does not permit you to SSH…` | `policyDenied` | `policyDenied` |
| `failed to look up local user` | `unknownLoginUser` | `unknownLoginUser` |
| `access denied` | `policyDenied` | `approvalDenied` |
| `failed to fetch next SSH action` | `dropped` | `approvalExpired` |
| Recusa do método `none` | `loginRefused` | `approvalDenied` |
| Prazo do login no transporte | `unreachable` | `approvalExpired` |
| Queda, com texto desconhecido ou sem texto | `dropped` | `dropped` |

Um `Target` sem usuário de login termina em `missingLoginUser` antes de o nome ser resolvido,
seja qual for a finalidade: nada é discado.

No Android, qualquer texto depois da Aprovação conta como recusa. Aqui não: é uma diferença pedida
nesta fatia.

### Confiança que muda

| O que aconteceu em Machines | Login em andamento | Enlace aberto |
| --- | --- | --- |
| Dano ou registro ilegível | falha ao conferir | continua |
| Publicação sem confirmação da pessoa | reconferido antes de entregar o enlace | continua |
| Redefinição | `trustWithdrawn` | continua |
| Substituição confirmada, chave fora do conjunto | `trustWithdrawn` | `identityReplaced` |
| Substituição confirmada, chave no conjunto | continua | continua |
| Máquina removida | `trustWithdrawn` | `machineRemoved` |

O enlace que continua mantém a sua chave até o fim: outra chave na renegociação encerra com
`hostKeyMismatch`. Toda conexão nova segue as regras do momento.

### Uma só causa

Cada tentativa tem um registro, `EndRecord`, do toque ao fim da conexão. Transporte, confiança, prazo e
cancelamento escrevem nele antes de fechar, e só ele decide.

| Já registrada | Chega depois | Vale |
| --- | --- | --- |
| Nenhuma | Qualquer | A que chega. Se o prazo já tinha vencido, a do prazo |
| Qualquer, menos divergência | Divergência, com a conexão ainda fechando | Divergência, a única exceção |
| Qualquer | Qualquer outra | A já registrada |

**Para a junção com o PR.** `TrustNews.receive` casa `.removed(machine)` com a mesma identidade que `run` entrega a
`begin(for:scene:)`. Se `begin` passar a receber outra, `TrustNews(about:)` recebe a mesma. Senão a remoção ocorrida antes
de `begin` voltar não encerra o login. O conflito de texto fica em `SSHAccess.swift`, em `login`: preservar a condição
`purpose.approvalWait == nil` nos dois `attempt.limit`, sem a qual a Tela remota ganha um segundo prazo, e o uso de
`snapshot.links` que o PR traz para achar as chaves salvas. Ainda em `SSHAccess`, `begin` recebe a marca da linha
que a pessoa tocou. Em `InteractiveTrust`, `registrations.accepted` passa para o novo `accept`, logo depois de `save`: em
`acceptIfUnpinned`, que Access já não usa, a marca de remoção ficaria para sempre.

A causa vale desde que acontece, e não de quando alguém olha: a falha do último endereço antes de as
discagens fecharem, a remoção ou o cancelamento antes de `begin` voltar, e o limite vencido quando a
chave chega antes do alarme atrasado. Nesse último caso ninguém é perguntado.

**Uma conferência antes de cada efeito.** `EndRecord.check()` responde pela causa registrada e pelo prazo no relógio, sem
depender do alarme. Até a chave ser aceita, `LinkCore.over()` soma o fim que o transporte já conhece e ainda não entregou:
antes do login, `probe` só informa o estado e volta na hora. A conferência fica imediatamente antes do efeito, sem
suspensão entre os dois.

| Efeito | Onde confere |
| --- | --- |
| Discar um endereço | `TransportLogin.reach`, em `next()` e de novo na fila, logo antes de `connect` |
| Fechar a última discagem | A causa entra antes do fechamento, na falha e na expiração dos 15 s |
| Começar o SSH no endereço vencedor | `LinkCore.start` |
| Mostrar a pergunta da identidade | `Questions.present`, a cada janela, na tarefa que a mostra |
| Distribuir a resposta às janelas | `Questions.decide` |
| Gravar a chave aceita | `TrustStore.accept`, antes de `save` |
| Mostrar a pergunta da primeira Seed | `TrustStore.seedDecision`, depois da última leitura, e `LoginAttempt.decide`, na tarefa que a mostra. Se ninguém a viu, a próxima consulta pergunta sem novo pedido |
| Gravar a primeira Seed, ou a chave automática de outra | `TrustStore.verifySeed`, antes de cada gravação |
| Responder ao transporte, que então autentica | `LinkCore.answer` |
| Levar a página de Aprovação e o andamento à janela | `LoginAttempt.banner`, e `tell` quando o aviso sai da fila |
| Abrir canal ou rodar comando | `LinkCore.call`, na fila, logo antes da chamada ao transporte. Na Tela remota, também `PrivateRoute.connect` |
| Publicar a resposta da Seed | `TrustStore.commit`, antes da primeira mudança |
| Entregar o enlace | `LoginAttempt.handOver` |

- O prazo da consulta corre também enquanto Machines confere a chave. A pergunta da primeira Seed e a Aprovação suspendem o relógio de rede. Cada uma tem teto de 30 minutos. Nos outros logins, o prazo até a primeira chave termina quando ela chega.
- Publicada a tempo, a resposta da Seed é sucesso, mesmo que o prazo vença durante a gravação.
- A chave divergente é comparada mesmo com a tentativa encerrada ou cancelada, e vence a causa registrada.
- **O que sobra.** Uma queda que o transporte ainda não leu do sistema, ou que acontece depois da conferência e antes de a
  gravação terminar, não impede a gravação. A chave gravada é a que a pessoa viu e aceitou, com a conexão de pé até onde se
  sabia. O mesmo vale para o sim já distribuído às outras janelas enquanto quem respondeu estava de pé. Depois do login, a
  publicação da Seed confere a causa registrada e o prazo, e não pergunta ao transporte: a resposta já chegou inteira.

Na Tela remota a rota escreve no mesmo registro, com os seus casos em
[PrivateRoute](../PrivateRoute/README.md#uma-só-causa).

## O que Access espera de Machines

| Ponto | Uso |
| --- | --- |
| `TrustStore`, recebido na construção | A composição usa `TrustStore.shared(storage:manual:hasDrafts:)` com o adaptador `TrustStorage`. Sem o argumento, `SSHAccess` não compila. Não há versão em memória no código de produção |
| `begin(for:scene:as:)`, e `begin(for:scene:)` para as Seeds | Início de cada tentativa. `unavailableNow` ou `corrupt` encerram antes do DNS |
| `origin(of:for:)` | Conferência da chave antes do login e de novo antes de entregar o enlace |
| `accept(_:for:unless:)` | Grava a resposta da pergunta de Access. Machines compara outra vez e confere, na mesma seção, se a tentativa acabou. `acceptIfUnpinned`, com pergunta própria, não é usado por Access |
| `verifySeed`, `commit`, `invalidate` | Bilhete da Seed, gasto só pelo exec que terminou com status 0 no mesmo enlace |
| `observe(_:)` | Avisa redefinição, remoção e substituição confirmada, depois de valerem e antes de a operação voltar. O observador só registra a causa: não espera, não chama Machines e não faz E/S. O que decorre dela roda em outra tarefa. `cancel()` o desliga na hora, inclusive para o aviso que está sendo dado a outros |
| `events()` | Os mesmos avisos, na mesma ordem, para quem pode esperar. Access não o usa |
| `requestReset`, `recoveryStates()`, `requestSeedConfirmation`, `requestIdentityConfirmation`, `requestReplacement` | A tela usa direto. Access só vê o efeito |

A remoção completa de Máquina ainda não existe. Quando existir, ela deve passar por
`invalidateForRemoval`, que já emite o aviso.

Depois de cancelar a pergunta da primeira Seed com ela na tela, Machines exige `retry: true`, como depois de recusar. Se
nenhuma janela chegou a recebê-la, o cancelamento não é recusa, e a próxima consulta pergunta sem novo pedido.
A tela passa `retry` quando a pessoa toca em Tentar de novo.

## Lista de Máquinas

`SSHAccess.listQuery()` recebe um `SeedRequest` de Machines. A janela entregue pela composição
deve implementar `AccessUI` e ter a cena do contexto. Sem essa correspondência não há login.
A entrega da pergunta gasta o pedido de repetição mesmo se a janela enfileirar a folha.
Depois de recusa, silêncio, queda ou cancelamento com a pergunta aberta, só outra ação explícita
permite perguntar. Antes da entrega, um fim preserva a decisão anterior.

A primeira URL válida marca a espera antes de avisar a janela. A confirmação de login encerra
a espera. Cada espera usa um teto próprio de 30 minutos, inclusive se o alarme atrasar.
No teto, a pergunta fica sem resposta ou a Aprovação expira. O saldo dos 30 segundos volta
a correr com a resposta. Só a consulta usa o prazo estendido da primeira chave no transporte.

O resultado distingue ausência de endereços (inclusive sem rede), erro do resolvedor, endereço
fora da tailnet, ausência de rota VPN, falta de resposta, chave ilegível ou diferente, recusa,
silêncio, interrupção, política, usuário inexistente, login recusado, Aprovação negada, expirada
ou interrompida e erros de confiança, inclusive resposta inválida. A chave confirmada em uma
gravação que atravessa o fim do login continua confirmada mesmo sem a lista.

Em Arquivos, cada abertura SFTP tem seu próprio cancelamento. O transporte libera a chamada
e descarta um canal tardio sem fechar o enlace. Uma queda termina o canal com a causa da
conexão. Antes da entrega de um enlace, uma remoção que sucede a última conferência ainda
encerra o login com `trustWithdrawn`.

As provas de integração estão em `SearchTests.swift` e `FileOpeningTests.swift`, nas suítes
`SeedTests` e `ChannelEndTests`.

## Mapa

Nenhum ID está portado. "Falta" é o que só Mac, tela ou aparelho prova. Os testes estão em
[AccessTests](../../ios/Packages/Access/Tests/AccessTests).

| ID | Teste | Falta |
| --- | --- | --- |
| P-009 | Access não grava nada em disco: a confiança é de Machines | Exclusão do backup, no adaptador de Machines |
| P-019 | `aChangedSeedIsSkippedAndTheWarningStays`, `aReinstalledSeedReturnsThroughASecondOne` | Aviso na tela |
| P-039 | `eachCauseHasItsName` | Observador de rede no iOS |
| P-040 | `eachCauseHasItsName`, só a causa | Abrir o Tailscale e repetir ao voltar |
| P-041 | `resolvesOnceAndDialsOnlyTheTailnet`, `anAddressIsNotLookedUp`, `theNextAddressStartsAfter250MillisecondsOrAFailure`, `losersAreClosedBeforeSSHAndTheAddressStays` | Resolvedor do sistema e rede só IPv6 |
| P-042 | `eachCauseHasItsName`, `thirtySecondsForNamesAndThirtyForTheFirstKey` | Aparelho com VPN desligada |
| P-043 | `aFirstLoginAsksOnceAndSaves`, `anotherKeyThanTheSavedOneIsNeverAskedAbout`, `onlyTheOwnersReplacementEndsAnOpenLink` | |
| P-044 | `theFirstSeedNeedsATapAndItsAnswerIsSavedFirst` | Mais restrito que o Android, que confia sem perguntar |
| P-045 | `refusalSilenceAndCancellingEndWithoutALogin`, `waitersShareTheQuestionNotTheConnection` | Folha da pergunta |
| P-046 | `aChangedKeyWinsOverTheDropThatFollows`, `anOpenLinkOutlivesAReset` | Textos e detalhes |
| P-047 | `everyRefusalHasItsCause` | Só `none` é prova do transporte, em Go. Textos na tela |
| P-048 | `onlyTheTailscalePageIsAccepted`, `theSameLoginContinuesOnceApproved` | Abrir a página |
| P-049 | `aSecondPageWaitsOneSecond`, `everyRefusalHasItsCause` | Prazo de 36 min, no transporte |
| P-050 | `everyRefusalHasItsCause`, `aHundredCancellationsLeaveNothing` | Aba e histórico |

| Design | Teste | Falta |
| --- | --- | --- |
| S1 | Cada causa tem um caso em `AccessError` | Capturas |
| S3, J1 | `theSameLoginContinuesOnceApproved` | Aparelho, com ida e volta |
| S4 | `anotherKeyThanTheSavedOneIsNeverAskedAbout` | Tela sem "continuar" |
| G1 | `refusalSilenceAndCancellingEndWithoutALogin` | Gestos da folha |
| G2, G3, G9, G17 | | Tela |
| G4 | | **Aberto**: conferir a impressão em Tailscale SSH real |
| G5 | `aRefusedFirstSeedAsksAgainOnlyWhenTheOwnerRetries` | Tela |
| G10 | `everyWaiterPointsToTheWindowThatAsksNow`, `aFirstSeedInAnotherWindowWaits` | Levar à outra janela |
| G15, G16 | `onlyTheOwnersReplacementEndsAnOpenLink` | Máquina reinstalada de verdade, tela |
| G18 | `aReinstalledSeedReturnsThroughASecondOne` | Tela |
| J3 | `aSecondPageWaitsOneSecond`, `aHundredCancellationsLeaveNothing` | Fechar a página do navegador |
| J5 | `everyRefusalHasItsCause` | Capturas |
| K2, K3 | `theRemoteScreenNeedsAConfirmedIdentityAndNeverAsks` | Folha 12.2 |

| Regra | Teste | Falta |
| --- | --- | --- |
| R01 | `publicClient`, com [check-client.sh](check-client.sh) | |
| R02 | Os de P-041 e P-042 | |
| R03 | `unreadableRecordsStopBeforeTheNetwork`, `anOpenLinkOutlivesAReset`, `aLoginUnderWayEndsWithTheTrustItBeganWith` | Adaptador de disco |
| R04 | `SeedTests` | |
| R05 | `waitersShareTheQuestionNotTheConnection`, `leavingTheQuestionHandsItOn`, `aWaiterLeavesAlone`, `theFirstOfTwoAcceptedKeysWins`, `theLastWordBeforeALinkIsFromMachines` | |
| R06 | `aFirstLoginAsksOnceAndSaves`, `aChangedKeyWinsOverTheDropThatFollows` | Negociação real, nos testes em Go |
| R07 | `ApprovalTests` | Navegador |
| R20 | `theRemoteScreenNeedsAConfirmedIdentityAndNeverAsks`, `aLinkOpensOnlyWhatItWasFor` | T41 e T42 |

| Contrato | Teste | Falta |
| --- | --- | --- |
| T01 | `publicClient` | Repetir no Mac |
| T02, T03 | `AddressTests` | NAT64 e rede só IPv6 |
| T04 | `unreadableRecordsStopBeforeTheNetwork` | Aparelho |
| T05, T06 | `SeedTests` | Aparelho |
| T07 | Testes de Machines | |
| T08 | `theFirstOfTwoAcceptedKeysWins`, `theLastWordBeforeALinkIsFromMachines` | |
| T09 | `aFirstLoginAsksOnceAndSaves`, só a preferência pedida | Chave negociada, nos testes em Go |
| T10 | `anOpenLinkOutlivesAReset`, `aChangedKeyWinsOverTheDropThatFollows` | Servidor real pela ponte |
| T11 | `LifetimeTests`, `ChannelEndTests`, `aDropWhileAskingIsADrop`, `everyRefusalHasItsCause` | |
| T12 | `onlyTheTailscalePageIsAccepted` | Mac: o `URL` da Apple |
| T13 | `aSecondPageWaitsOneSecond`, `theSameLoginContinuesOnceApproved` | Aparelho com MFA |
| T38 | `aReinstalledSeedReturnsThroughASecondOne` e testes de Machines | Tela |
| T40 | `aLinkOpensOnlyWhatItWasFor` | sshd e RFB, nos testes em Go e na ponte |

## Provas por defeito

Um defeito por vez, em uma cópia dos pacotes. A suíte inteira passa antes do primeiro e depois do
último. "Não termina" é uma espera que o defeito deixa pendurada: a rodada a cortou em 20 s, e na
suíte o limite de 1 min a transforma em falha.

| Critério | Defeito | Teste que pega |
| --- | --- | --- |
| 1 | Aceitar endereço fora da tailnet | `resolvesOnceAndDialsOnlyTheTailnet` |
| 1 | Só tentar o próximo endereço depois de falha | `theNextAddressStartsAfter250MillisecondsOrAFailure`, não termina |
| 1 | Iniciar SSH com os perdedores abertos | `losersAreClosedBeforeSSHAndTheAddressStays` |
| 1 | Culpar a VPN sem prova | `eachCauseHasItsName` |
| 1 | Contar o tempo da pessoa no prazo | `thirtySecondsForNamesAndThirtyForTheFirstKey` |
| 2 | Aceitar a chave antes da decisão | `aChangedKeyWinsOverTheDropThatFollows` falha, `waitersShareTheQuestionNotTheConnection` não termina |
| 2 | Tomar a recusa da primeira Seed como aceite | `aRefusedFirstSeedAsksAgainOnlyWhenTheOwnerRetries` |
| 2 | Seguir para o login sem ter gravado a chave | `aKeyThatCannotBeSavedIsNotUsed` |
| 2 | Abrir a Tela remota com chave só automática | `theRemoteScreenNeedsAConfirmedIdentityAndNeverAsks` |
| 3 | Perguntar em cada janela | `waitersShareTheQuestionNotTheConnection`, não termina |
| 3 | Levar a pergunta junto com quem sai | `leavingTheQuestionHandsItOn`, não termina |
| 3 | Não avisar os outros quando a pergunta muda de janela | `everyWaiterPointsToTheWindowThatAsksNow`, não termina |
| 3 | Avisar a janela fora da ordem da tentativa | `decidingElsewhereComesAfterCheckingTheIdentity`, `aSlowWindowKeepsItsOrderAndHoldsNobodyElse` |
| 4 | Manter o login em andamento na substituição confirmada | `aConfirmedReplacementEndsTheLoginUnderWay`, não termina |
| 4 | Aceitar outra chave na renegociação | `aChangedKeyWinsOverTheDropThatFollows` |
| 4 | Deixar a queda encobrir a chave trocada | `aChangedKeyWinsOverTheDropThatFollows` |
| 4 | Encerrar o enlace aberto ao redefinir | `anOpenLinkOutlivesAReset` |
| 4 | Manter o login em andamento ao redefinir | `aLoginUnderWayEndsWithTheTrustItBeganWith`, não termina |
| 4 | Manter o enlace da Máquina removida | `removingAMachineEndsOnlyItsLinks`, não termina |
| 4 | Manter o enlace com a chave aposentada | `onlyTheOwnersReplacementEndsAnOpenLink`, não termina |
| 4 | Encerrar o enlace cuja chave segue confirmada | `aKeyThatStaysConfirmedKeepsItsLink` |
| 4 | Entregar o enlace sem reconferir a confiança | `theLastWordBeforeALinkIsFromMachines` |
| 4 | Machines avisar antes de gravar | `onlyTheOwnersDecisionsAreEventsAndOnlyOnceTheyTookEffect`, em Machines |
| 5 | Mostrar a segunda URL na hora | `aSecondPageWaitsOneSecond`, não termina |
| 5 | Aceitar outro host no texto bruto | `onlyTheTailscalePageIsAccepted` |
| 5 | Tomar texto desconhecido como negação | `everyRefusalHasItsCause`, `otherTextNeverHoldsOrFailsALogin` |
| 5 | Ler aviso anterior à chave | `aBannerBeforeTheKeyIsNotRead` |
| 6 | Tratar usuário inexistente como política | `everyRefusalHasItsCause` |
| 6 | Pôr a impressão no texto do erro | `nothingPrivateReachesADescription` |
| 6 | Descartar a pergunta antes de registrar a queda | `aDropWhileAskingIsADrop` |
| 6 | Tomar a queda na pergunta da Seed por recusa | `aDropWhileAskingAboutTheFirstSeedIsNotARefusal` |
| 6 | Registrar a falha do último endereço só depois de fechar as discagens | `theLastFailedDialIsTheCauseBeforeTheDialsClose` |
| 6 | Guardar a remoção ou o cancelamento anterior a `begin` em vez de registrar | `whatEndsALoginBeforeItBeginsKeepsItsOrder` |
| 6 | Perguntar por uma chave que chegou depois do limite | `aKeyAfterTheLimitIsNeverAskedAbout` |
| 6 | Parar o prazo da consulta durante a conferência sem pergunta | `timeInMachinesWithoutAQuestionCounts` |
| 6 | Discar, ou abrir canal, com o prazo vencido na fila | `aDialThatWaitsPastTheLimitNeverBegins`, `aChannelThatWaitsPastTheLimitNeverOpens` |
| 6 | Perguntar pela primeira Seed quando o fim já é conhecido | `anEndBeforeTheFirstSeedIsShownAsksNobody`; `anEndDuringTheLastReadAsksNobody`, em Machines |
| 6 | Tomar por recusa o cancelamento antes de a pergunta da Seed aparecer | `aCancellationBeforeTheFirstSeedIsShownIsNotARefusal` |
| 6 | Mostrar a pergunta da Seed depois de contá-la como não vista | `theFirstSeedIsNotShownOnceItCountsAsUnseen` |
| 6 | Não tomar por recusa o cancelamento com a pergunta da Seed na tela | `aCancellationWithTheFirstSeedShownIsARefusal` |
| 6 | Dar uma resposta a quem espera enquanto a janela que pergunta já acabou | `nothingHappensWhileTheOthersPointToAWindowThatIsOver` |
| 6 | Deixar de comparar a chave quando a tarefa já foi cancelada | `anotherKeySavedDuringTheQuestionOutranksTheEnd` |
| 6 | Avisar quem saiu durante o aviso | `whoLeavesDuringANoticeIsNotCalled`, em Machines |
| 7 | Gravar a lista apesar da chave trocada na consulta | `aKeyThatChangesDuringTheQuerySavesNothing` |
| 7 | Devolver a lista sem gravar | `aDropOrAFailedWriteReturnsNoList` |
| 7 | Aceitar status de erro | `onlyAWholeAnswerOfACommandThatEndedWellIsSaved` |
| 7 | Perder o aviso de chave trocada | `aChangedSeedIsSkippedAndTheWarningStays` |
| 7 | Seguir para a próxima Seed depois da recusa | `anUnreachableSeedGivesWayAndARefusalDoesNot` |
| 8 | Pedir o canal com outra finalidade | `aLinkOpensOnlyWhatItWasFor` |
| 8 | Pedir o canal duas vezes | `aLinkOpensOnlyWhatItWasFor` |
| 9 | Desconhecer `eof` | `everyCodeOfTheTransportIsKnown` |
| 9 | Tomar `eof` por fim da conexão e esperar por ele, como em revisão anterior | `anEndedShellFailsItsOwnWritesAndNotTheLink`, `anEndedScreenFailsItsOwnWritesAndNotTheLink`, não terminam |
| 9 | Esperar o fim do enlace por um código desconhecido | `noCodeHoldsACall`, não termina |
| 9 | Não largar a espera ao cancelar | `cancellingAlwaysLetsGo`, não termina |
| 9 | Ignorar a resposta que o transporte não aceitou | `anAnswerThatFailsEndsTheLogin`, não termina |
| 9 | Reter o enlace esquecido | `aHundredForgottenLinksClose`, não termina |
| 9 | Não fechar a conexão de quem cancelou | `aHundredCancellationsLeaveNothing`, não termina |
| 9 | Bloquear o conjunto cooperativo | `blockedCallsHoldNeitherThePoolNorTheMainThread`, não termina |

Um defeito não é pego: retirar a segunda conferência da URL, feita depois de Foundation. A do texto
bruto já recusa os mesmos endereços no Linux. Ela fica como segunda barreira, e o `URL` da Apple só se
prova no Mac.
