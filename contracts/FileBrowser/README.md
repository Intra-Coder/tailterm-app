# Arquivos durante uma visita

Fatia Linux de alto risco. [FileBrowser](../../ios/Packages/FileBrowser) usa somente [FileListing](../FileListing). Os IDs continuam em avaliação. A prova local usa uma Máquina em memória e a API pública do pacote.

## Integração

- Na composição, instanciar `FileBrowser` com a identidade opaca da Máquina (`MachineID` de Machines quando disponível). A lista e a Sessão podem iniciar a apresentação. Cada visita tem seu próprio navegador e enlace. Preservar o ator durante alterações de layout. Enviar `.start` ao apresentar e `.close` ao sair. A tela envia os eventos em ordem, inclusive a posição da lista descartada. Uma operação pode ser cancelada enquanto aguarda a Máquina, então a tela precisa continuar aceitando Voltar e Fechar. O callback síncrono `changed` deve apenas enfileirar o estado para a apresentação, preservando a ordem de publicação.
- A abertura injetada recebe a Máquina e um callback. Access autentica e fornece um adaptador dos canais de Arquivos. A composição informa `.approval` ou `.vpn` enquanto espera e `nil` ao retomar a abertura, por exemplo quando a VPN volta. A conclusão da própria tentativa retoma a operação. O adaptador interrompe uma tentativa cancelada, incluindo uma conexão ainda em abertura. Se apesar disso devolver uma visita, o navegador a fecha.
- O adaptador de `RemoteFiles` entrega nomes e caminhos em bytes, lista sem resolver links, lê o alvo como escrito e distingue LSTAT de STAT pelo argumento `follow`. Precisa aceitar chamadas simultâneas na mesma listagem, até 16 resoluções de link em curso. O navegador entrega uma lista completa na ordem de entrada. Enquanto a nova lista não chega, ou se houver erro ou cancelamento, conserva a última. O adaptador deve reter o fim, recusar novas chamadas após ele, acordar operações e observadores com a mesma causa, inclusive na troca de chave, e interromper operações canceladas. Uma redefinição da confiança por si só não termina a visita autenticada. Cada abertura passa pelas verificações atuais de Access.
- A intenção de arquivo é o retorno do evento, sem reprodução na rotação. Editor e Transfers decidem limites e abertura. A composição consulta o inventário de Editor por Máquina para a faixa de pendências, inclusive fechadas e ilegíveis (T36). Este pacote não lê rascunhos nem publica arquivos. Antes de despachar Voltar, a composição deve cancelar uma transferência ou outra superfície que ela própria abriu.

### Contrato da tela de Arquivos

Este PR não tem tela. A composição usa os valores de `BrowserState`, inclusive para prévias, e traduz os casos para pt-BR. O último elemento da trilha é a pasta atual.

| Regra | Comportamento e prova pela API pública |
| --- | --- |
| R1 | `.remember` pode chegar após a troca. Só a posição da pasta visível muda a tela. Sair apaga todas. `latePosition`, `byteHistoryAndScroll`. |
| R2 | O controle usa `showHidden` e a lista usa `FileListing(state.entries, showHidden: state.listedWithHidden, zone: ...)`. Cada pedido leva o filtro desejado naquele momento. `folderInheritsToggle`. |
| R3 | Sem pasta carregada, não mostrar mensagem de pasta vazia. Com pasta e sem linhas, `hasOmittedHidden` distingue “Só há arquivos ocultos aqui.” de “Pasta vazia.”. Omitir pelo nome, sem ler o link oculto. `hiddenEvidence`, `folderInheritsToggle`. |
| R4 | Falha, cancelamento, queda e abertura de arquivo restauram o controle ao filtro visível. Repetir ou reconectar recupera o filtro do pedido. `failedHiddenToggle`, `supersededToggle`, `reconnectHiddenToggle`, `idleReconnectKeepsFilter`. |
| R5 | Em `.opening` e `.waiting`, desativar toques. Voltar ou `.cancelWait` sem pasta sai. Com pasta, cancela para `.ended(.cancelled)` e preserva pasta, posição, campo, texto e histórico. `lateOpening`, `cancelOpening`, `cancelOpeningBeforeHome`, `cancelKeepsField`, `backDuringOpening`, `cancelWithoutWaitNotice`. |
| R6 | Em fim reconectável, Voltar dispensa o campo primeiro. Sem histórico sai. Com histórico pede uma nova abertura para o passo anterior e só o consome ao chegar. A prévia do gesto usa `backLeavesVisit`. `backReconnectsToHistory`, `backDuringOpening`. |
| R7 | Toque em linha, na trilha ou em Ir pode reconectar ao próprio alvo após o fechamento. Nada reabre sozinho. Sem enlace, desativar recarga, repetição e alternância de ocultos. Oferecer Reconectar se `canReconnect`. `reconnectByTap`, `idleEnd`, `drainBeforeOpening`. |
| R8 | Divergência bloqueia ações e mantém o aviso mesmo com histórico. Sem SFTP, Voltar dispensa o campo ou sai. `mismatchDuringNavigation`, `unavailableWithHistory`. |
| R9 | Usar `field.text` apenas para preencher ao abrir o campo. A tela mantém o texto em edição. Sem pasta carregada, o campo começa vazio e aceita salto absoluto. Relativo ou til precisam da base resolvida. Ao dispensar o campo ou abrir um arquivo, restaura-se a falha da pasta pessoal com sua repetição. Se uma falha de pasta e o erro local do campo coexistem, oferecer Tentar de novo só no aviso da pasta. Dispensar o campo durante essa repetição não restaura o aviso antigo. O campo mostra bytes inválidos como �; o trecho da pasta atual que a pessoa manteve volta aos bytes originais. `unreadableHome`, `noResolvedHome`, `homeListingRetryAfterFile`, `invalidJumpKeepsHomeRetry`, `invalidJumpKeepsFolderRetry`, `dismissDuringHomeRetry`, `addingToAPathKeepsItsInvalidBytes` e, na tela, `anErrorInThePathFieldKeepsTheRetryOfTheFolder`. |
| R10 | Enviar `.open(entry, in: folder)` com a pasta e a entrada da linha original, mesmo após recarga. A consulta pelo caminho determina o tipo e o tamanho atuais. `tapAfterRefresh`, `oldRowUsesOriginalFolder`. |
| R11 | O alvo inicial é `~`, embora a consulta seja REALPATH de ponto. Uma Máquina inalcançável antes do SSH permite nova tentativa. `unresolvedHomeTarget`, `unreachableOpening`, `failedOpening`. |

### Motivos de Access

`VisitEnd` rege as ações e o estado. Para o texto, a composição guarda o motivo tipado de Access por tentativa e o limpa ao começar a próxima. Sem esse motivo, usa texto geral. A confirmação, a impressão apresentada e a página de Aprovação ficam em Access e na composição, vinculadas à tentativa. Nenhum texto de erro livre atravessa o pacote. A queda durante a Aprovação segue a seção 11.6 do design.

| Access ou etapa da tentativa | VisitEnd |
| --- | --- |
| `unreachable`, `outsideTailnet`, `vpnOff` ou falha de transporte antes de concluir o SSH | `.unreachable` |
| `dropped` depois da entrega ou durante a Aprovação | `.dropped` |
| `loginRefused`, `policyDenied`, `unknownLoginUser`, `missingLoginUser` | `.refused` |
| `declined` (HostKeyDeclined) ou `cancelled` (ClosedByOwner) | `.cancelled` |
| `hostKeyMismatch` ou divergência na verificação de confiança | `.identityMismatch` |
| `sftpUnavailable`, `channelRefused` ou `channelEnded` ao abrir o SFTP, sem canais. Sem repetição | `.sftpUnavailable` |
| Os mesmos motivos depois que o SFTP abriu nesta visita. Permite reconectar. `lostFilesReopenTheSameFolder` | `.sftpLost` |
| `sftpUnavailable` em uma operação de Transfers nos canais já abertos. Permite repetir depois de reconectar | `.dropped` |
| `approvalDenied` | `.approvalDenied` |
| `approvalExpired` | `.approvalExpired` |
| `machineRemoved` | `.machineRemoved` |
| `chooseMachine`, da composição. Não reconecta, conserva a pasta e Voltar sai. `choosingTheMachineKeepsTheFolderAndDialsNothing` | `.chooseMachine` |

## Diferenças e limites

- P-104 segue `SftpRemoteFiles.absolutePath` do Android. No salto, `~` abre a pasta pessoal resolvida pela Máquina. `~/nome` e `~nome` procuram `nome` dentro dela, sem consultar outra conta. A normalização lexical vem depois da expansão, por isso `~nome/../d` vai para `d` na pasta pessoal. O evento `.jump` admite texto ou `RemotePath` com bytes não UTF-8. Ao tocar numa entrada listada, o til faz parte do nome. Em READLINK, cada segmento é seguido fisicamente antes do próximo, inclusive antes de `..`.
- Em P-091 e P-105, a seção 11.6 do design conserva a pasta, rolagem e texto ao cancelar uma espera com pasta aberta. A tentativa cancelada não continua a listar por trás do campo. Sem pasta aberta, cancelar sai. Em P-106, o Android pode redirecionar uma reconexão em curso ao passo anterior. No iOS, Voltar cancela tanto em abertura quanto em espera, para que uma mudança de fase sozinha não mude o gesto. Só o Voltar seguinte pode buscar a pasta anterior. Em P-101 a intenção preserva a entrada também no salto digitado e no tipo sem suporte.
- O iPad usa painel de 320 a 480 pt ou pilha conforme a janela, com alvos iOS de 44 pt no lugar dos 48 dp do Android. A2, A3 e A7 são de apresentação. A4 e J4 têm apenas a parte de estado testável em Linux. S1 ainda exige capturas. Não houve ensaio de rede, SFTP real, login, VPN, MFA, Mac ou aparelho.

## Mapa de aceitação

[Testes de navegação](../../ios/Packages/FileBrowser/Tests/FileBrowserTests/NavigationTests.swift) · [links](../../ios/Packages/FileBrowser/Tests/FileBrowserTests/LinkTests.swift) · [visita](../../ios/Packages/FileBrowser/Tests/FileBrowserTests/VisitTests.swift) · [contrato da tela](../../ios/Packages/FileBrowser/Tests/FileBrowserTests/PresentationTests.swift) · [Máquina controlável](../../ios/Packages/FileBrowser/Tests/FileBrowserTests/MachineDouble.swift)

| ID | Design | Prova Linux | Mac ou aparelho |
| --- | --- | --- | --- |
| P-089 | A2, A3 | `oneVisit` e `homeRetryAndRoot` resolvem ponto e listam a pasta pessoal da Máquina | Abrir de Máquinas e da Sessão, conferir um SSH próprio e nenhuma aba nova |
| P-090 | A4 | `oneVisit`, `lateOpening`, `cancelledVisit`, `resumeTarget` | Girar, mudar janela e conferir liberação real dos canais |
| P-091 | J4, S1 | `vpnResumesOpening`, `staleWaitNotice`, `cancelOpening`, `cancelReconnect`, `resumeTarget`, `deniedJump` | T13 completo com Aprovação, VPN, MFA e foco |
| P-092 | S1 | `unreachableOpening` e `failedOpening` distinguem recusa e SFTP indisponível | Títulos, nome da Máquina e opções de saída |
| P-093 | S1 | `idleEnd`, `mismatchDuringNavigation`, `endDuringReadLink`, `failedOpening` | T10 com renegociação real, alerta e impressão |
| P-094 | A2, A3, A7 | `byteHistoryAndScroll`, `oneVisit` | Barra, Fechar em um toque e controles de janela |
| P-095 | S1 | `previewState`, `lateOpening`, `supersededAndRefresh`, `cancelledVisit` | Progresso inicial e barra fina sobre a lista antiga |
| P-100 | S1 | `boundedLinkReads`, `cancelLinkWalk`, `listCommitsAtomically`, `chainAndIntent`, `fortyHops`, `brokenAndCyclic`, `linkPermissions`, `deniedParentStillShowsListing` | Distintivo e alvo, símbolos de controle e leitura integral |
| P-101 | S1 | Os testes de P-100 e `fileIntentAndRetry` | Abertura da superfície indicada pela intenção |
| P-102 | A4, A7 | `byteHistoryAndScroll`, `pathField` | Rolagem até o fim, segmento atual, alvos e VoiceOver |
| P-103 | A7 | `pathField`, `jumpSyntax`, `byteHistoryAndScroll` | Foco, seleção, colagem, teclado e Ir |
| P-104 | A4 | `jumpSyntax`, `tildeBytes`, `fileIntentAndRetry`, `chainAndIntent` | Submissão pela seta e pelo teclado |
| P-105 | S1, J4 | `pathField`, `dismissPending`, `retryJumpAndBack`, `deniedJump` | Anúncio do erro no campo |
| P-106 | A4, J4 | `retryJumpAndBack`, `cancelledBack`, `chainAndIntent`, `pathField`, `cancelReconnect` | Voltar por gesto, transferência e editor sobrepostos |
| P-107 | A4 | `latePosition`, `byteHistoryAndScroll`, `supersededAndRefresh` | Puxar e conferir o deslocamento depois de girar |
| P-108 | S1 | `invalidNamesAndFailure`, `fileIntentAndRetry`, `resumeTarget`, `brokenAndCyclic`, `idleEnd` | Textos pt-BR, prefixo, repetição e acessibilidade |

## Prova de regressão

```sh
timeout 120 swift test --package-path ios/Packages/FileBrowser -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

### Salto inválido com pasta aberta em revisão anterior

Depois de um salto absoluto para `/etc` sem pasta pessoal resolvida, digitar `~` não pode apagar a repetição de uma subpasta que falhou. O teste falhou em revisão anterior e na cópia com o defeito isolado. Os 58 testes passaram antes e depois do ensaio e na cópia de controle.

| Defeito isolado | Teste que falhou |
| --- | --- |
| Perder a repetição de uma subpasta após salto com til sem pasta pessoal resolvida | `invalidJumpKeepsFolderRetry` |

### Revalidação de R9 em revisão anterior

Os dois testes novos reproduziram as falhas do campo em revisão anterior. Depois da correção, os 57 testes passaram antes e depois do ensaio e na cópia de controle. Cada defeito foi recolocado em uma cópia separada.

| Defeito isolado | Teste que falhou |
| --- | --- |
| Restaurar o aviso antigo ao fechar o campo durante a repetição da pasta pessoal | `dismissDuringHomeRetry` |
| Apagar a repetição da pasta pessoal após salto inválido sem base resolvida | `invalidJumpKeepsHomeRetry` |

### Revisão de revisão anterior

Swift 6.2.4 no Linux. Antes das correções, a prova de concorrência mediu uma única leitura simultânea. Os testes também reproduziram a perda de posição, o filtro incorreto, a espera sem saída, o salto bloqueado, o toque descartado e o alvo inicial incorreto. A prova de queda ociosa reproduziu a perda do filtro depois da reconexão.

Os 55 testes passaram antes e depois do ensaio e na cópia de controle. Cada uma das 22 cópias seguintes teve um único defeito. Os testes e FileListing permaneceram iguais em todas as cópias.

| Defeito isolado | Teste que falhou |
| --- | --- |
| Ler os links em série, pico de 1 | `boundedLinkReads` |
| Ler sem limite, pico de 38 para 40 links | `boundedLinkReads` |
| Reabrir sem esperar o fechamento anterior | `drainBeforeOpening` |
| Aceitar aviso de espera de uma tentativa antiga | `staleWaitNotice` |
| Continuar o percurso após cancelamento entre componentes | `cancelLinkWalk` |
| Descartar a posição de outra pasta da visita | `latePosition` |
| Manter o controle de ocultos diferente da lista após falha ou abertura de arquivo | `failedHiddenToggle`, `supersededToggle` |
| Esquecer que houve ocultos omitidos | `hiddenEvidence` |
| Ignorar o filtro guardado ao repetir ou reconectar | `failedHiddenToggle`, `reconnectHiddenToggle` |
| Ignorar Voltar na abertura | `backDuringOpening` |
| Permitir cancelar só depois do aviso de espera | `cancelWithoutWaitNotice` |
| Impedir Voltar ao passo anterior após queda | `backReconnectsToHistory` |
| Impedir reconexão pelo toque | `reconnectByTap` |
| Reter a visita sem SFTP e com histórico ao voltar | `unavailableWithHistory` |
| Exigir pasta carregada para abrir o campo | `unreadableHome` |
| Perder a falha e a repetição da pasta pessoal | `noResolvedHome`, `homeListingRetryAfterFile` |
| Usar a pasta atual no toque de uma linha antiga | `oldRowUsesOriginalFolder` |
| Exigir a presença da linha inteira após recarga | `tapAfterRefresh` |
| Tratar Máquina inalcançável como queda | `unreachableOpening` |
| Apresentar ponto no lugar de til antes de resolver a pasta pessoal | `unresolvedHomeTarget` |
| Manter a espera após o retorno da VPN | `vpnResumesOpening` |
| Perder o filtro da pasta quando o enlace cai ocioso | `idleReconnectKeepsFilter` |

### Rodada anterior de P-104

Antes da correção de P-104, `jumpSyntax` falhou ao procurar `~nome` a partir de uma pasta aninhada. Com a correção, os 27 testes passaram em Swift 6.2.4 no Linux antes e depois do ensaio.

Compilei dez cópias independentes do módulo, cada uma com um único defeito. Todas usaram os mesmos objetos dos testes e de FileListing. Uma cópia de controle sem mudança passou nos 27 testes. Cada defeito provocou a falha esperada em pelo menos um teste. Os 11 testes selecionados falharam nas respectivas cópias.

Na rodada anterior, `invalidNamesAndFailure` injetava `.failed` e esperava `.failed`, por isso continuava verde quando todas as falhas viravam genéricas. Agora o teste também repete a mesma pasta com `.permission` e detecta a perda da causa.

| Defeito isolado | Teste que falhou | Expectativa violada |
| --- | --- | --- |
| Deixar o enlace tardio aberto | `lateOpening` | Um único fechamento |
| Aceitar no máximo 39 links | `fortyHops` | Abrir a imagem com 40 saltos e classificar o 41º como ciclo |
| Omitir o erro de salto no campo | `pathField` | Campo com `.missing` |
| Manter no histórico o passo já consumido | `retryJumpAndBack` | Voltar à pasta pessoal e poder sair |
| Aplicar a listagem depois de sair | `cancelledVisit` | Visita fechada e sem pasta |
| Descartar a posição ao listar | `byteHistoryAndScroll` | Restaurar índice e deslocamento |
| Substituir a causa do erro por falha genérica | `fileIntentAndRetry`, `invalidNamesAndFailure` | Preservar `.missing` e `.permission` |
| Oferecer reconexão após divergência | `failedOpening` | Bloquear reconexão em `.identityMismatch` |
| Tratar a espera de VPN como Aprovação | `resumeTarget` | Mostrar `.waiting(.vpn)` |
| Emitir destino no lugar do caminho da entrada | `chainAndIntent` | Conservar o caminho do link no toque e no salto |

## Correspondência com o Android

As linhas abaixo apontam para os métodos na base de Listagem. Cada entrada cita o teste Swift ou a fronteira onde fica a prova. Os conjuntos de ordenação de RemoteFilesListingTest estão em [Listagem](../FileListing). Download e referências de imagens de RemoteFilesTest pertencem a Transfers e Preview. Os testes de Editor, Download e Preview que exercitam o navegador com essas superfícies dependem das respectivas fatias.

### [RemoteFilesPipeliningTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesPipeliningTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`theLinksOfAFolderAreReadSeveralAtATime`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesPipeliningTest.kt#L105) | `boundedLinkReads` conta as leituras simultâneas de 40 links. `listCommitsAtomically` e `cancelLinkWalk` verificam fim e cancelamento. Os testes de leitura de conteúdo ficam para Editor e Transfers. |

### [FileBrowserTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`openingAMachineListsTheLoginUsersHome`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L58) | oneVisit |
| [`acceptingAFirstUseKeyRemembersItAndOpensTheListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L72) | Access confere a chave e registra confiança antes de entregar a visita |
| [`decliningAFirstUseKeyEndsTheAttemptWithoutLoggingInOrRememberingIt`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L90) | Access confere a chave e registra confiança antes de entregar a visita |
| [`aChangedHostKeyEndsBrowsingAndIdentifiesTheRequestedFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L105) | mismatchDuringNavigation |
| [`openingTheApprovalAndGrantingItContinuesTheSameLogin`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L127) | resumeTarget e cancelOpening |
| [`leavingWhileWaitingForApprovalEndsTheLogin`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L148) | resumeTarget e cancelOpening |
| [`aRefusedLoginShowsTheSameReasonAsASession`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L162) | failedOpening |
| [`aMachineWithoutSftpShowsThatFilesAreUnavailable`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L174) | failedOpening |
| [`openingAFolderShowsItsListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L184) | byteHistoryAndScroll |
| [`openingALinkToAFolderShowsTheTargetListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L198) | chainAndIntent |
| [`jumpingToATypedPathOpensTheFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L213) | jumpSyntax e pathField |
| [`aMissingTypedPathKeepsTheFolderAndListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L227) | jumpSyntax e pathField |
| [`aQueuedListingFailureCannotInterruptNewerNavigation`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L241) | supersededAndRefresh |
| [`reconnectKeepsTheLastShownFolderWhenAnOlderListingIsQueued`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L273) | cancelledVisit e resumeTarget |
| [`aFolderTheLoginUserCannotReadLeavesThePreviousListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L311) | retryJumpAndBack |
| [`togglingHiddenFilesShowsAndHidesThemInTheCurrentFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L331) | byteHistoryAndScroll |
| [`refreshingListsAFileCreatedOnTheMachine`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L353) | supersededAndRefresh |
| [`leavingClosesTheSshConnection`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L369) | oneVisit |
| [`startingAgainForRotationDoesNotOpenAnotherConnection`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserTest.kt#L380) | oneVisit |

### [FileBrowserBreadcrumbTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`aNestedFoldersSegmentsRunFromTheRootWithOnlyTheLastCurrent`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt#L27) | byteHistoryAndScroll |
| [`theHomeFoldersOnlySegmentIsCurrent`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt#L50) | oneVisit e byteHistoryAndScroll |
| [`navigatingToARootFolderMarksItAloneAsCurrent`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt#L65) | byteHistoryAndScroll |
| [`theRootItselfIsASingleCurrentSegment`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt#L84) | byteHistoryAndScroll |
| [`theSegmentsFollowNavigationBackUp`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserBreadcrumbTest.kt#L99) | byteHistoryAndScroll |

### [FileBrowserHistoryTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`backRetracesTheTypedJumpAndTheOpenedFolderThenLeaves`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L46) | jumpSyntax e byteHistoryAndScroll |
| [`theStateTellsBeforeBackWhetherBackLeavesTheVisit`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L71) | jumpSyntax e byteHistoryAndScroll |
| [`anOpenPathEntryKeepsBackInTheVisitAtItsStart`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L91) | pathField |
| [`aMismatchAfterAStepKeepsBackInTheVisit`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L104) | mismatchDuringNavigation |
| [`openingACrumbPushesThePreviousFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L123) | jumpSyntax e byteHistoryAndScroll |
| [`openingALinkToAFolderPushesThePreviousFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L143) | chainAndIntent |
| [`openingAFileIsNotAStepBackRetraces`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L159) | chainAndIntent |
| [`backNeverReversesIntoTheFolderItJustLeft`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L172) | jumpSyntax e byteHistoryAndScroll |
| [`aFailedTypedJumpIsNotAStep`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L191) | pathField |
| [`refreshingAndTogglingHiddenAreNotSteps`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L212) | jumpSyntax e byteHistoryAndScroll |
| [`aRetriedBackCompletesThePopWithoutDoublePopping`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L233) | retryJumpAndBack |
| [`aFailedBackDoesNotConsumeItsStep`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L268) | retryJumpAndBack |
| [`aCancelledBackDoesNotConsumeItsStep`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L301) | cancelledBack |
| [`backWithoutAConnectionReAimsTheReconnectAtTheStep`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L332) | backReconnectsToHistory e backDuringOpening |
| [`backDuringTheFirstConnectionLeaves`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L356) | lateOpening |
| [`closeLeavesFromAnyDepth`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserHistoryTest.kt#L366) | jumpSyntax e byteHistoryAndScroll |

### [FileBrowserPathEntryTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`theEntryStaysHiddenUntilOpenedPrefilledWithTheCurrentPath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L41) | pathField |
| [`openingTheEntryInANestedFolderPrefillsThatFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L53) | pathField |
| [`aMissingTypedPathPutsNotFoundOnTheOpenEntryAndKeepsTheFolderAndListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L70) | pathField |
| [`aSuccessfulJumpClosesTheEntry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L94) | jumpSyntax |
| [`aSuccessfulJumpToTheCurrentFolderAlsoClosesTheEntry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L110) | jumpSyntax |
| [`navigationThroughTheListingClosesTheEntry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L124) | pathField |
| [`aCrumbTapClosesTheEntry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L139) | pathField |
| [`aReloadOfTheSameFolderKeepsTheEntryOpen`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L157) | pathField |
| [`backOnAnOpenEntryClosesItWithoutRetracingAStep`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L173) | pathField |
| [`dismissingTheEntryDropsItsErrorAndItsRetry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L193) | pathField |
| [`dismissingAClosedEntryIsNotHandled`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L214) | pathField |
| [`aFoldersErrorDoesNotTouchTheEntry`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L223) | pathField |
| [`dismissingTheEntryMidJumpAbandonsAFailingJump`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L246) | dismissPending |
| [`dismissingTheEntryMidJumpAbandonsASucceedingJump`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L271) | dismissPending |
| [`openingAnAlreadyOpenEntryKeepsItAsItIs`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L293) | pathField |
| [`aRetriedTypedPathStillLandsWhenTheEntryStaysOpen`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L336) | retryJumpAndBack |
| [`dismissingTheEntryDuringARetrysReconnectListsTheCurrentFolderInstead`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L354) | cancelReconnect e deniedJump preservam a pasta e abandonam o pedido, sem redirecionar a abertura |
| [`cancellingTheApprovalAfterDismissingTheEntryReportsTheFolderNotThePath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L381) | cancelReconnect e deniedJump preservam a pasta e abandonam o pedido, sem redirecionar a abertura |
| [`closingTheEntryAfterADeniedRetryReconnectsToTheFolderOnScreen`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L440) | deniedJump |
| [`backOnTheEntryAfterADeniedRetryReconnectsToTheFolderOnScreen`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L445) | deniedJump |
| [`reconnectingWithTheEntryStillOpenAfterADeniedRetryReattemptsThePath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L452) | deniedJump |
| [`submittingTheUntouchedPrefillClosesTheEntryWhereTheOwnerIs`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserPathEntryTest.kt#L469) | jumpSyntax |

### [FileBrowserRetryTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`retryAfterRestoringFolderPermissionOpensThatFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L33) | pathField e retryJumpAndBack |
| [`retryOfATypedPathReattemptsTheSubmittedPath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L64) | pathField e retryJumpAndBack |
| [`retryReopensTheFailedFolderAfterAConnectionDrop`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L83) | resumeTarget |
| [`aFileThatDisappearedFromTheListingCanBeOpenedAfterItReturns`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L108) | fileIntentAndRetry |
| [`anEntryFromTheListingKeepsWhitespaceInItsPath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L136) | fileIntentAndRetry |
| [`connectingNamesTheMachineAndFolderLoadingKeepsThePreviousListing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L153) | lateOpening e supersededAndRefresh |
| [`scrollPositionsAreRestoredForEachFolderAndSurviveRefresh`](../../core/src/test/kotlin/tech/intrador/tailterm/files/FileBrowserRetryTest.kt#L175) | byteHistoryAndScroll |

### [RemoteFilesTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`aCredentialFreeLoginReachesTheHomeFolderWithoutAnyOtherAuthMethod`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L80) | oneVisit cobre a pasta. Access escolhe o Usuário de login e o método |
| [`resolveFollowsAbsoluteHomeRelativeAndRelativePaths`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L91) | jumpSyntax, tildeBytes e pathField |
| [`resolveOfAMissingPathIsNotFound`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L127) | jumpSyntax e pathField |
| [`theLoginUsesTheMachinesLoginUser`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L140) | oneVisit cobre a pasta. Access escolhe o Usuário de login e o método |
| [`listingPutsFoldersFirstThenSortsByNameAndReportsFields`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L148) | FileListing cobre ordenação e metadados (P-097 a P-099) |
| [`linksAreListedWithTheirOwnKindAndTargetKindAndTargetDetails`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L191) | chainAndIntent |
| [`aLinkToAFolderResolvesAndListsTheTargetFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L226) | chainAndIntent |
| [`aLinkToAFileResolvesToTheTargetFile`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L248) | chainAndIntent |
| [`aBrokenLinkIsNotFound`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L264) | brokenAndCyclic |
| [`aFolderThatCannotBeReadIsPermissionDenied`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L276) | retryJumpAndBack e pathField |
| [`aPathThatCannotBeReadIsPermissionDenied`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L290) | brokenAndCyclic |
| [`aFolderThatNoLongerExistsIsNotFound`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L305) | retryJumpAndBack e pathField |
| [`aDroppedConnectionIsDisconnected`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L315) | resumeTarget e idleEnd |
| [`openActionFollowsTheExtensionInEitherCase`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L604) | fileIntentAndRetry e FileListing (P-109) |
| [`aHostKeyMatchingNoPinIsRefusedBeforeAnyLoginAttempt`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L636) | Access valida e lembra chaves antes da entrega |
| [`aMachineWithNoPinnedKeyIsNotLoggedInToBeforeTheOwnerConfirmsIt`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L651) | Access valida e lembra chaves antes da entrega |
| [`aConfirmedFirstUseKeyIsRememberedAndOpens`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L668) | Access valida e lembra chaves antes da entrega |
| [`aDeclinedFirstUseKeyLeavesNothingRememberedAndNoLogin`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L681) | Access valida e lembra chaves antes da entrega |
| [`anApprovalIsReportedAndLeavingTheWaitEndsTheHeldLogin`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L692) | cancelOpening |
| [`aMachineThatDoesNotServeSftpIsReported`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L713) | failedOpening |
| [`closingTheFilesReleasesTheConnection`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L722) | oneVisit e lateOpening |
| [`aConnectionCompletedAsTheCallerIsCancelledIsClosed`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesTest.kt#L732) | oneVisit e lateOpening |

### [RemoteFilesAccessTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`anApprovalIsReportedAndTheHomeFolderIsListedOnceGranted`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L97) | resumeTarget e cancelOpening |
| [`cancellingWhileWaitingForTheApprovalClosesTheConnection`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L118) | resumeTarget e cancelOpening |
| [`aDeniedApprovalFailsAsApprovalDenied`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L135) | deniedJump. Access distingue recusa e expiração reais |
| [`anApprovalThatTimesOutOnTailscaleFailsAsApprovalExpired`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L147) | deniedJump. Access distingue recusa e expiração reais |
| [`aFirstUseKeyConfirmedOnceIsRememberedAndNotAskedAgain`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L159) | Access e Machines compartilham confiança, sem cadastro local neste pacote |
| [`aKeyConfirmedInTheFileBrowserIsUsedByLaterSessionsWithoutAsking`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L172) | Access e Machines compartilham confiança, sem cadastro local neste pacote |
| [`aKeyConfirmedInASessionIsUsedByLaterFileBrowsersWithoutAsking`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L187) | Access e Machines compartilham confiança, sem cadastro local neste pacote |
| [`aRememberedKeyIsEnforcedWhenTheMachinePresentsAnotherOne`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L203) | Access e Machines compartilham confiança, sem cadastro local neste pacote |
| [`aDeclinedFirstUseKeyMakesNoLoginAndIsAskedAgainNextTime`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L223) | Access e Machines compartilham confiança, sem cadastro local neste pacote |
| [`withNoTailnetRouteTheOpeningFailsAsVpnOffWithoutConnecting`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L238) | resumeTarget e cancelOpening. Detecção de rota em Access |
| [`aMachineThatCannotBeReachedWithoutARouteIsVpnOff`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L250) | resumeTarget e cancelOpening. Detecção de rota em Access |
| [`aLoginThePolicyDeniesFailsAsPolicyDenied`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L268) | failedOpening. Diagnóstico de política, usuário e método fica em Access |
| [`aLoginUserThatDoesNotExistFailsAsUnknownLoginUser`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L274) | failedOpening. Diagnóstico de política, usuário e método fica em Access |
| [`aRefusedLoginFailsAsLoginRefused`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L280) | failedOpening. Diagnóstico de política, usuário e método fica em Access |
| [`aMachineThatRefusesTheSftpSubsystemDoesNotServeFiles`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L286) | failedOpening. Diagnóstico de política, usuário e método fica em Access |
| [`aKeyChangedAtAReExchangeWhileBrowsingIsAMismatch`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesAccessTest.kt#L296) | idleEnd e mismatchDuringNavigation. Renegociação SSH fica em Access |

### [RemoteFilesListingTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`eachLinkCarriesItsTargetPathAsWritten`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L211) | chainAndIntent |
| [`aBrokenLinkIsMarkedBrokenAndKeepsItsTarget`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L233) | brokenAndCyclic |
| [`aLinkChainResolvesToItsFinalTargetButKeepsTheFirstTargetPath`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L345) | chainAndIntent |
| [`aChainThroughNormalizationResolvesItsFinalName`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L370) | chainAndIntent |
| [`aBrokenChainIsMissingNotResolved`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L388) | brokenAndCyclic |
| [`aLinkCycleIsCyclicNotMissing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L405) | brokenAndCyclic |
| [`aLinkIntoAnUnreadableFolderIsInaccessibleNotMissing`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L423) | brokenAndCyclic |
| [`aRowAndItsTapReadTheFinalTargetTheSameWayWhenOnlyFollowingItIsRefused`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L446) | linkPermissions |
| [`aChainedLinkRowDescribesExactlyWhatItsTapOpens`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L475) | chainAndIntent |
| [`aLinkWrittenWithATrailingSlashMustLeadToAFolder`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L500) | brokenAndCyclic |
| [`aNameAfterAFileInALinkTargetBreaksTheLink`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L540) | brokenAndCyclic |
| [`aTransportFailureThrownWhileReadingALinkIsADisconnect`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L556) | endDuringReadLink |
| [`aTransportFailureAfterAChangedHostKeyWhileReadingALinkIsTheMismatch`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L577) | endDuringReadLink |
| [`eachLinkIsReadOncePerRowItsChainCrosses`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L602) | chainAndIntent |
| [`aRowAndItsTapReadTheLinkItselfTheSameWayWhenOnlyNamingItIsRefused`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L626) | linkPermissions |
| [`aLinkListedThroughAnAliasedFolderIsReadOnce`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L661) | chainAndIntent segue o destino físico ao entrar. A API não lista diretamente uma pasta por alias |
| [`aRefusedReadlinkIsNotAskedAgainAndInventsNoTarget`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L682) | linkPermissions |
| [`aRowAndItsTapAgreeWhenOnlyTheFolderOwnStatIsRefused`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L701) | linkPermissions |
| [`aRowAndItsTapAgreeWhenOnlyTheRootOwnStatIsRefused`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesListingTest.kt#L722) | linkPermissions |

### [RemoteFilesLostConnectionTest](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesLostConnectionTest.kt)

| Caso Kotlin | Teste Swift ou limite |
| --- | --- |
| [`anOperationItsCallerCancelledEndsAsCancelled`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesLostConnectionTest.kt#L110) | dismissPending e cancelledVisit. Cancelamento de fila SFTP cabe ao adaptador |
| [`aClosedTransportReadsAsDisconnected`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesLostConnectionTest.kt#L134) | idleEnd e endDuringReadLink. O adaptador converte exceções de canal, transporte e fila na causa retida |
| [`aClosedChannelReadsAsDisconnected`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesLostConnectionTest.kt#L138) | idleEnd e endDuringReadLink. O adaptador converte exceções de canal, transporte e fila na causa retida |
| [`aCancelledRequestQueueReadsAsDisconnected`](../../core/src/test/kotlin/tech/intrador/tailterm/files/RemoteFilesLostConnectionTest.kt#L142) | idleEnd e endDuringReadLink. O adaptador converte exceções de canal, transporte e fila na causa retida |
