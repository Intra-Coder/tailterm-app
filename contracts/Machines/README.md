# Máquinas no Linux

Este mapa cobre a lógica da lista com dados sintéticos. Nenhum ID tem aceite de porte.
A classe da fatia Base é de alto risco. Esta parte não abre conexões e não constitui
autorização para conectar.

## Consumo

A composição do app obtém o ator único com `MachineList.shared` e o injeta em todas as
janelas. Cada janela consome seu próprio `states()`. A primeira assinatura inicia
a consulta e já entrega o cache. A próxima recebe o valor atual sem reiniciar a busca.
O fluxo guarda o valor mais novo para quem estiver atrasado. A idade é recalculada
na virada de cada minuto desde a resposta. `refreshIfIdle()` serve para puxar ou tentar
de novo. A consulta que pode perguntar usa `touch(in:)` para um toque e `refresh()` para a
busca automática. O app continua com a consulta sintética e o login desligado.

### Origem e espera da consulta

`search` acompanha a busca e seu resultado com identificador, origem, cena, ordem e nome inicial.
Com o provedor assíncrono `window`, a automática sem dona fica em `waiting == .deferred` antes
de resolver ou iniciar o relógio. O toque assume essa busca. Depois de iniciada a rede, outro
toque é recusado sem alterar a dona nem autorizar uma pergunta futura. A automática nunca
substitui uma busca tocada em curso, inclusive antes da chave. A partir do pedido de Aprovação,
nenhuma atualização automática substitui a busca até o fim do comando, seja qual for a origem.
Assim, a busca abre no máximo uma página. A entrega da pergunta consome a repetição da busca
tocada. Cada consulta recebe o mesmo contexto em `SeedRequest`.

`waiting` distingue pergunta e Aprovação com nome e cena. Desbloquear ou atualizar durante a
espera preserva a busca. Salvar as mesmas Seeds, acrescentar nomes ou reordenar mantém a
busca tocada e a ordem nova vale para a próxima. Na busca tocada ou adiada, retirar qualquer
nome do contexto encerra a tentativa com `seedsChanged`, mesmo se ainda falta consultar esse
nome. A janela retira a pergunta ou a Aprovação e o toque seguinte começa pelo primeiro nome
da lista atual. Depois do sim e imediatamente antes da gravação, a Seed ainda precisa constar
da lista. Se a escrita já começou, a lista aguarda seu resultado. A chave salva aparece como
`confirmedWithoutList` e a remoção descarta a posição na ordem anterior.

`cancel(_:scene:)` só cancela a geração indicada e, quando informada, exige a cena dona.
Cancelar a consulta impede avançar. A janela que sai retira a pergunta sem transferi-la.
`stopped` informa o motivo, a espera em que a busca terminou, a Seed e a próxima pelo nome.
Um toque usa esse nome na ordem agora salva. Se ele saiu, o toque consome a indicação e avisa
a mudança sem consultar. O toque seguinte começa pelo primeiro nome da lista atual. Cancelar
a busca adiada ou retirar uma Seed antes da chegada da janela não avança a posição.
Aprovação pedida e não concluída bloqueia toda busca automática até um toque, inclusive quando
o aviso ainda estava na fila ou a conexão caiu. As causas detalhadas ficam em `SearchFailure`.
`confirmedWithoutList` indica chave gravada e lista ausente. A redefinição da confiança retira
as linhas do cache de todas as janelas mesmo quando a próxima consulta exige toque.
As telas podem continuar usando `MachineListState.Failure`.

A tabela executável `searchTransitions` em `SearchTransitions.swift` cruza toque, atualização
automática, retirada da primeira ou segunda Seed, cancelamento, desbloqueio, queda e resposta
com 15 situações da lista. Inclui a escrita em curso e o comando após Aprovação nas duas origens.
Os limites entre a entrega, as releituras e a escrita são cobertos por `aDropAfterYesNeedsATouch`
e `cancellationFromTheWriteReportsTheSavedKey`.

Cada janela mantém seu `MachineBrowser` e chama `content(for:)` a cada valor. A origem
também aparece na busca. Só os grupos trazem os avisos da descoberta e as recentes.
Reabrir uma busca já ativa preserva o texto. Um resultado vazio de `matches` inclui
o texto a apresentar. As ações de uma linha são destinos que a composição liga às
outras fatias. `opened` registra uma Sessão aberta ou retomada.

### Edição e fechamento da folha

A janela conserva `OptionsDraft` e `SeedDraft` durante a edição e a recriação da tela.
Ao sair sem salvar, se `isDirty`, pede confirmação antes de `discard()`. O Login user
aceita espaços internos, como no Kotlin. Apenas as pontas são aparadas.

1. Antes de salvar Seeds, a tela chama `add()` para um nome pendente válido. Se for
   inválido ou repetido, mantém a folha aberta com o motivo de `validation`. Um campo
   em branco pode ser ignorado. O pacote grava apenas `names` e não inclui `input`
   automaticamente.
2. `save` grava as Seeds e retorna sem esperar resposta de rede. Se há próxima Seed indicada,
   exigência de toque, busca tocada ou espera em curso, salvar não inicia descoberta.
   Na busca tocada ou adiada, retirar qualquer nome da busca a encerra. Na automática que
   já iniciou a rede, retirar a Seed em uso interrompe a pergunta ou encerra a Aprovação.
   A automática que já pediu Aprovação também fica protegida durante o comando, enquanto
   a Seed em uso permanecer. Nos demais casos, salvar inicia uma automática em `loading`
   com as linhas anteriores. A folha fecha ao receber
   sucesso, mesmo que a Seed nunca responda.
3. Falha de gravação mantém a folha e a edição para repetir. Não muda a fase nem
   inicia outra consulta. Nas opções, se a leitura para salvar falhar, `save` lança
   `StorageFailure.load` sem substituir as escolhas das outras Máquinas.

Duas janelas podem editar Seeds a partir da mesma preferência. A segunda a salvar recebe
`StorageFailure.stale`, ou `.load` se a lista não puder ser relida, e nada é gravado. Só a troca
confirmada de uma lista ilegível dispensa essa leitura. `addManual` aceita repetir um
cadastro já salvo sem duplicá-lo nem distinguir esse sucesso do primeiro. Uma
Máquina também reportada pela Seed continua aparecendo apenas com os dados dela.

### Leitura, cache e avisos

- Sem preferência de Seeds, valem as três padrão. Só a lista lida vazia produz
  `noSeeds`. A falha `seedsUnreadable` mantém a lista disponível e não consulta
  nenhuma Seed, nem as padrão. Tentar de novo relê a preferência.
- A tela exibe a faixa `manualReadFailed` mesmo durante a busca, independentemente
  da fase e junto das linhas disponíveis. A próxima publicação após a recuperação
  retira a faixa. Se a Seed respondeu sem linhas, a falha das manuais mantém
  `ready`. Com leitura bem-sucedida e nenhuma linha, a fase é `empty`. O grupo
  Offline começa recolhido. `noneOnline` exige sucesso, manuais lidas e uma ou
  mais Máquinas, todas offline.
- Cada `MachineStore` substitui um valor inteiro ou lança erro, inclusive na leitura
  de um registro inválido. Os acessos são síncronos no ator. O cache reúne somente
  a resposta da Seed e sua origem opcional. Se ainda não houver resposta em memória,
  o ator tenta reler o cache antes de publicar `loading` e novamente se nenhuma Seed
  responder. Calcula `hasCache` depois dessa tentativa. Cache ilegível não gera aviso
  próprio. Uma resposta em memória, mesmo vazia ou com gravação falha, prevalece
  sobre o disco.
- O adaptador que reconstrói `Machine` e `MachineSource` a partir do cache ficará no
  alvo `Machines`. Assim a validação do formato persistido poderá usar os
  inicializadores internos sem permitir que consumidores fabriquem linhas ou
  procedência. O armazenamento de bytes ficará no adaptador da plataforma.
  O relógio e a consulta entram por funções injetadas. Os testes usam memória e o
  JSON do próprio teste Kotlin, por referência.

## Mapa de verificação

Os códigos vêm de `04-design.md`, seções 8 e 14. Para todas as telas ainda faltam A1, A6,
F1 e F2 em Xcode e simulador, mais S1 para as capturas dos estados. A tela integrada
ainda precisa validar foco, anúncio da busca e texto grande.

| ID | Design | Testes no Linux | Falta no Mac ou no aparelho |
| --- | --- | --- | --- |
| P-013 | S1, B2 | `twoWindowsShareOneStartupAndConcurrentEdits`, `latestRequestAlonePublishesAndPersists`, `failedCacheWriteKeepsFreshRowsInMemory`, `recoveredCacheAppearsWhileLoading`, `cacheRecoversDuringFailedDiscovery`, `olderCacheCannotReplaceUnsavedAnswer`, `processOwnerIsSharedAcrossCompositions` | Gesto e atalho para atualizar, início e persistência após encerrar o app |
| P-014 | S1 | `fixtureAndFallback`, `savingSeedsRefreshesOnlyAddedNamesAndKeepsEmptyPreference`, `queryCancellationStopsDiscovery` | Consulta real com Login user, comando sem PTY, saída e limite de 30 s |
| P-015 | S1, F3 | `fixtureAndFallback`, `onlyOfflineAndRowDestinations` e os filtros de `DirectoryTests` | Conferir dados da rota real e leitura da linha |
| P-016 | A1, S1 | `fixtureAndFallback`, `searchAndGroupsAreLocalToEachWindow` | Ordem visual e estado por forma e texto |
| P-017 | S1, F1, F3 | `cacheAndAgeSurviveFailure`, `legacyCacheOmitsSource`, `minuteBoundaryPublishesWithoutAnotherAction` | Título, idade ao voltar do fundo, truncamento e anúncio da origem |
| P-018 | S1 | `emptyAndFailureWithoutCache`, `cacheAndAgeSurviveFailure`, `readFailuresDegradeOnlyTheirOwnListData`, `unreadableSeedsNeverUseDefaultsAndRetryReadsAgain`, `manualWarningCoexistsWithDiscoveryFailureAndClearsOnRetry` | Aviso, repetição e rota VPN no aparelho |
| P-020 | A6, S1 | `emptyAndFailureWithoutCache`, `onlyOfflineAndRowDestinations`, `searchAndGroupsAreLocalToEachWindow`, `missingManualRowsDoNotImplyEmptyOrNoneOnline` | Ilustração, contagens e controle de expansão |
| P-021 | F1, F3 | `fixtureAndFallback`, `manualEntriesReturnAfterSeedStopsListingThem` | Ícones, marca Manual e VoiceOver |
| P-024 | C4, F3 | `onlyOfflineAndRowDestinations` | Pasta, menu, clique secundário, toque longo e navegação real |
| P-026 | S1, B2 | `searchAndGroupsAreLocalToEachWindow` | Busca nativa, teclado, foco e Voltar |
| P-030 | S1, F2 | `acceptsAndroidNamesAndAddresses`, `rejectsInvalidInputWithReason` | Folha, teclado e motivo junto ao campo |
| P-031 | S1 | `manualEntriesReturnAfterSeedStopsListingThem`, `manualFailureDoesNotPublishOrOverwrite` | Persistência real, mensagem e repetição |
| P-032 | C4, F3 | `optionsFollowNameAndRetainFailedDraft`, `recentNamesAreBoundedVisibleAndCurrent` | Folha, seleção do endereço e aplicação na próxima Sessão |
| P-034 | A4, S1 | `optionsFollowNameAndRetainFailedDraft`, `readFailuresDegradeOnlyTheirOwnListData`, `savingOptionsRequiresAReadableStore` | Recriação da folha, aviso de descarte e erro de gravação |
| P-037 | F3, F4 | `seedValidationOrderAndDiscard` | Numeração, arraste e reordenação pelo teclado e VoiceOver |
| P-038 | S1, F4 | `savingSeedsRefreshesOnlyAddedNamesAndKeepsEmptyPreference`, `readFailuresDegradeOnlyTheirOwnListData`, `savingSeedsReturnsWhileQueryNeverAnswers`, `savingSeedsSupersedesAnOlderAnswer` | Salvar, confirmar descarte e restaurar após reinício |

## Limites e diferenças

- A lista de demonstração de `MachineList` continua aceitando JSON sintético. O
  cache independente dessa demonstração não autoriza acesso. Para a integração
  com Acesso, a lista e as identidades vêm juntas de `TrustStore.state()`.
  Nunca reaplicar chaves a partir da projeção da lista ou do cache antigo.
- Ainda faltam adaptadores de armazenamento e de transporte, integração da cena,
  textos em pt-BR, interface e verificação independente. O teste com dois observadores
  não testa janelas reais do iPad.

## Execução local

```sh
swift test --package-path ios/Packages/Machines -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## Confiança · alto risco

`TrustStore` e `MachineList` rodam cada um numa fila serial própria (`DiskQueue`), fora das
threads que as tarefas do Swift dividem. Um armazenamento síncrono lento segura só o seu ator.
A criação da lista não lê o cache: isso fica para o primeiro turno dela.
Provas: `aSlowTrustRecordLeavesTheRestOfTheAppRunning`,
`aSlowMachineListLeavesTheRestOfTheAppRunning` e
`aSlowCacheWhenTheListOpensLeavesTheRestOfTheAppRunning`.

O registro de confiança usa um único ator, `TrustStore.shared(storage:directory:manual:cache:unlocked:hasDrafts:)`. O armazenamento
síncrono mantém a exclusão até a troca completa. Os testes injetam falhas no
adaptador e recriam o ator sobre a mesma memória para simular reinício. No app, o adaptador Apple
persiste os pins cifrados e autenticados. O cadastro de épocas usa disco e independe
da confiança. O adaptador em memória só existe nos testes.

### Contrato com Acesso

1. Abrir uma tentativa com `begin(for:scene:)` antes da conexão. A tentativa
   opaca reúne Máquina, época do cadastro, janela, operação e revisão da
   redefinição. Cada abertura precisa de uma nova tentativa. Chamar
   `close(scene:)` ao fechar a janela e cancelar a tarefa ao sair da operação.
2. Em Sessão e Arquivos, Access pergunta uma vez por todas as janelas e grava com `accept(_:for:unless:)`, que compara
   outra vez e confere se a tentativa acabou, sem suspensão antes da gravação. `verifySeed` e `commit` recebem a mesma
   conferência. Para quem não tem pergunta própria, `acceptIfUnpinned` centraliza comparação e pergunta.
   A origem vem do registro ou do aceite naquele pedido. O chamador não pode
   fornecê-la. A mesma Máquina e o mesmo blob compartilham uma pergunta. A
   função `waiting` identifica a janela responsável. Falha anterior à troca
   devolve `writeFailed` e exige nova pergunta no acesso seguinte. Se a troca
   aconteceu, `published` interrompe a abertura e exige sincronização. Acesso deve abortar
   se não puder distinguir o aceite explícito do observador em espera.
3. Em consulta, `verifySeed` usa a única função de pergunta da janela de origem.
   A primeira Seed requer toque mesmo com identidade manual. Após recusa,
   `retry: true` só cabe na ação explícita de tentar novamente. A consulta
   exige que a gravação tenha terminado. Depois de reler a confiança e logo antes
   de começar a gravação da primeira Seed, Machines confere a janela, o cancelamento,
   a presença da Seed perguntada e se a consulta ainda está no prazo.
   A entrega à janela é o marco. Uma queda a partir daí exige novo toque, inclusive depois
   do sim, durante qualquer releitura ou na última conferência antes de gravar. A chave
   fica sem gravação. Antes da entrega, continua valendo a decisão anterior.
   O cancelamento que chega depois do início da escrita aguarda o resultado. Se a chave
   foi salva, a lista mostra a confirmação sem lista, nunca confirmação interrompida.
   Uma gravação iniciada no prazo termina e a confirmação devolve sucesso quando
   o armazenamento confirma a chave, mesmo que o prazo vença nesse intervalo. O prazo da consulta
   não vale para a confirmação independente de identidade ou de Seed.
   Acesso conserva o bilhete na tentativa,
   cria `DiscoveryCandidate` apenas com o JSON do mesmo enlace e chama `commit`.
   Em erro, cancelamento ou resposta inválida, chama `invalidate`. O pacote
   valida a estrutura, a associação com o bilhete e a Seed. Só Acesso pode
   provar que o JSON veio daquele SSH e que o comando terminou com sucesso.
4. **P-019, parecer P2-3 do PR.** Se a identidade da própria Seed mudou,
   recusar antes de login, ignorar a resposta e avançar. A consulta injetada
   sinaliza `TrustError.mismatch`. `MachineListState.changedSeeds` conserva
   cada nome na ordem até o fim da busca, inclusive com sucesso posterior ou
   cache. Uma divergência publicada para outra Máquina bloqueia só aquele nome.
   Recusa do dono e falha de confiança nesta gravação interrompem a busca.
   Um bloqueio por gravação anterior pula a Seed com `refreshRequired`.
5. Em Tela remota, consultar `origin(of:for:)` para o blob apresentado antes
   de autenticar. Só `allowsRemoteScreen == true` é suficiente. Sem identidade
   ou com origem só automática, sair da visita. Fora dela, oferecer
   `requestIdentityConfirmation` e `confirmIdentity` com a impressão daquele
   blob. Isso não promove outra chave do conjunto nem a própria Seed.
6. A renegociação de uma Sessão ou visita aberta compara com o primeiro blob
   do enlace, inclusive após dano ou redefinição. Uma segunda chave publicada
   não permite troca durante a conexão. Acesso também ordena algoritmos,
   inclusive RSA, e trata o encerramento. Essas ações não rodam aqui.

### Decisões e recuperação

- Só um contêiner comprovadamente vazio admite `absent` e descarte do item
  órfão. `unavailableNow` pede nova leitura. `corrupt` admite apenas nova leitura
  ou confirmação separada de redefinição. O sucesso gera `present` vazio.
  O adaptador Apple autentica o registro com o UUID da instalação e pede
  exclusão de backup. A época fica separada. `invalidateForRemoval` só
  retira a época e invalida tentativas, e hoje serve apenas aos testes. O produto usa `MachineList.remove`.
- **Diferença do Android em P-043/P-044.** Além do toque inicial, uma Seed
  automática nunca acrescenta nem retira uma chave existente. Com continuidade,
  uma publicação estabelecida substitui o conjunto inteiro. Sem continuidade,
  só corrige diretamente uma origem exclusivamente automática, com aviso.
  Uma linha ilegível ocupa o nome e não casa com nenhuma chave. Uma publicação
  vazia ou omitida preserva o estado.
- Para promover uma Seed automática, chamar `requestSeedConfirmation` e
  `confirmSeed`, depois consultar com novo bilhete. Se uma automática bloquear
  a única Seed, o dono pode conferir de forma independente a chave **já salva**.
  Se a própria Seed foi reinstalada, é necessária outra Seed confirmada.
- Só `requestReplacement` com publicação estabelecida disjunta vigente apresenta
  os conjuntos salvo e novo. `refreshRequired` manda consultar novamente, inclusive
  após reinício. `replaceIdentity` revalida a fonte, a revisão da publicação,
  a época e a versão dos pins. Cancelar mantém a marca. Uma troca nunca abre
  conexão automaticamente.
- Cada autorização e bilhete vale uma vez, inclusive em erro de gravação.
  O ator guarda o vínculo em memória e expira o identificador após cinco
  minutos de relógio monotônico a partir da emissão. A espera pelo toque
  antecede a emissão. O prazo é uma escolha local para limitar autorizações
  abandonadas. Saída da cena, reinício ou redefinição também as revogam.
- A troca inclui linhas da lista, origem, data, avisos e pins. Se a gravação
  falhar, o registro anterior permanece íntegro e `needsRefresh` bloqueia os
  nomes afetados no processo. Após reinício pode voltar a valer a última
  identidade salva. O adaptador persistente terá de garantir essa atomicidade.

### Mapa da confiança

Nenhum ID tem aceite de porte. Os testes da coluna Linux usam exclusivamente
valores locais. G4 continua obrigatório para fechar Base e Acesso.

| ID | Design | Testes no Linux | Falta no Mac ou no aparelho |
| --- | --- | --- | --- |
| P-013, P-014, P-017, P-018 | S1, G6–G8 | T04/T06/T34 `inaccessibleOrDamagedNeverPrompts`, `seedAndListFailuresAreAtomic`, `resetNeedsTheSameLiveDecision` | Proteção, instalação, bloqueio, restauração, Keychain, cache real e capturas |
| P-019 | S4, G6, G18 | T05 `changedSeedIsSkippedAndReported`, `onlyNewTicketAfterSeedPromotionCanReplaceReinstalledSeed` | Aviso por Seed e acesso real pela segunda |
| P-035, P-036 | M1–M7, G8 | T34/T37 `resetPreservesEpochButNotAttemptsOrTickets`, `suspendedTouchRechecksLiveState` | Remoção integral, rascunho e salvamento pendente, Sessão e Arquivos ativos |
| P-043 | G11–G18, S4 | T01/T05/T07/T38 `validatedWireFormatAndFingerprint`, `rotationReplacesTheEntireSetOnlyFromEstablishedSeed`, `invalidLinesStillPinAndOmissionPreserves`, `consentBoundToExactPublication`, `restartRequiresFreshPublicationAndChangingItDuringQuestionRefuses` | KEX, renegociação, conferência de todas as impressões, VoiceOver e janela real |
| P-044 | G1–G6, G9–G10 | T05/T06 `firstSeedIsSeparateFromManualAndRefusalStopsDiscovery`, `refusalDoesNotAskNextSeed`, `automaticSeedsCannotPromoteEachOtherOrThemselves`, `ticketMustMatchOneLiveQuery` | G4 com Tailscale SSH e OpenSSH, toque precoce, teclado e autenticação real |
| P-045, P-046 | S4, G9–G10, G15 | T08 `sameKeySharesOneQuestionAndWaitIsCancellable`, `differentKeysOnlyFirstWins`, `failedManualWriteAsksAgain` | Duas cenas reais, foco, cancelamento e apresentação da divergência |
| P-144 | S1, A8 | T05/T38 e pré-condição de T30 `automaticCorrectionVersusTouchedIdentity`, `automaticConsentCannotBeTransferred`, `identityChangeDuringTouchCannotPromoteNewSet` | Acesso, Rota, ausência de login com chave apenas automática e T41/T42 |

### T01 · cliente Swift externo

No Linux, `publicTrustClient` executa o cliente na suíte, inclusive no CI.
Para repetir isoladamente após compilar, executar `bash contracts/Machines/check-client.sh` na raiz.
O cliente é compilado diretamente com `swiftc -typecheck` como módulo externo,
sem acesso de pacote ou `@testable`. Compila o uso de um bilhete emitido e
exige diagnóstico específico para construção, decodificação, mutação e commit
sem bilhete. O compilador protege a API comum. Não prova que um callback
injetado corresponde a um gesto real, nem protege contra código inseguro no
mesmo processo. A composição só deve expor as operações de tela à UI.

### Prova por mutação · Linux no SHA revisão anterior

Uma alteração por execução, com restauração da fonte antes da seguinte.
Os testes são os da tabela. Cada linha identifica a proteção que saiu e
a observação que o teste perdeu ao rodar com o defeito.

| Proteção retirada | Teste que falhou | Efeito observado |
| --- | --- | --- |
| Substituição integral, somando as chaves anteriores | `rotationReplacesTheEntireSetOnlyFromEstablishedSeed` | B continuou aceita |
| Restrição da fonte automática com continuidade | `rotationReplacesTheEntireSetOnlyFromEstablishedSeed` | B saiu antes da publicação estabelecida |
| Respeito ao aceite por toque numa correção | `automaticCorrectionVersusTouchedIdentity` | A troca dispensou a conferência |
| Restrição da Tela remota para origem só automática | `automaticCorrectionVersusTouchedIdentity` | A chave automática passou no filtro |
| Registro do toque por blob | `automaticCorrectionVersusTouchedIdentity` | A chave conferida não ganhou a procedência |
| Consumo do identificador | `ticketMustMatchOneLiveQuery` | Uma cópia voltou a gravar |
| Expiração do bilhete | `ticketMustMatchOneLiveQuery` | A consulta vencida gravou |
| Vínculo entre candidato e bilhete | `ticketMustMatchOneLiveQuery` | Outro bilhete da mesma Seed serviu |
| Invalidação explícita | `ticketMustMatchOneLiveQuery` | O cancelamento deixou o bilhete utilizável |
| Revisão da autoridade | `onlyNewTicketAfterSeedPromotionCanReplaceReinstalledSeed` | O bilhete antigo ganhou os poderes novos |
| Bloqueio após erro na publicação | `seedAndListFailuresAreAtomic` | B voltou a valer no processo |
| Comparação depois da pergunta | `differentKeysOnlyFirstWins` | A resposta atrasada sobrescreveu a vencedora |
| Invalidação da época na remoção | `resetPreservesEpochButNotAttemptsOrTickets` | A readição reutilizou a época |
| Revisão da redefinição na abertura | `resetPreservesEpochButNotAttemptsOrTickets` | A tentativa anterior gravou |
| Exigência da marca junto ao registro | `inaccessibleOrDamagedNeverPrompts` | Registro sem marca passou por íntegro |
| Descarte de item órfão | `inaccessibleOrDamagedNeverPrompts` | Restou o item da instalação anterior |
| Acúmulo das Seeds divergentes | `changedSeedIsSkippedAndReported` | O aviso desapareceu |
| Espera por nova ação após recusa | `firstSeedIsSeparateFromManualAndRefusalStopsDiscovery` | A segunda Seed pôde perguntar sozinha |
| Retenção de linha ilegível | `invalidLinesStillPinAndOmissionPreserves` | A Máquina sem chave válida abriu a pergunta |
| Rejeição de bytes excedentes | `validatedWireFormatAndFingerprint` | O blob com sufixo passou |
| Revisão exata da publicação | `restartRequiresFreshPublicationAndChangingItDuringQuestionRefuses` | A decisão sobre B foi emitida após publicação de C |
| Comparação do nome da Seed com duas Seeds de chave igual | `ticketMustMatchOneLiveQuery` | A outra Seed gravou sua resposta |
| Revogação da janela fechada | `closedSceneCannotStartOrResumeAnOpening` | A janela pôde iniciar outra tentativa |
| Verificação de vestígio ao faltar a marca | `inaccessibleOrDamagedNeverPrompts` | Registro existente passou por instalação limpa |
| Conferência da instalação | `inaccessibleOrDamagedNeverPrompts` | Uma restauração incompatível passou por íntegra |
| Troca do registro pelo novo, regravando o anterior | `seedAndListFailuresAreAtomic` | A chave publicada não ficou disponível |
| Propagação do erro ao persistir a Seed | `seedAndListFailuresAreAtomic` | A gravação falhou e mesmo assim saiu bilhete |
| Conferência do cancelamento | `suspendedTouchRechecksLiveState` | O toque de uma tarefa cancelada gravou |
| Versão dos pins ao promover uma Seed | `automaticConsentCannotBeTransferred` | A promoção antiga serviu para um conjunto alterado |
| Bloqueio por nome | `automaticCorrectionVersusTouchedIdentity` | A chave antiga funcionou durante a divergência |
| Separação entre Self e par filtrado | `unlistedPeerCannotSupplyKeysForSelf` | Um par fora da lista forneceu a chave de Self |

No controle positivo de T01, abrir um inicializador por vez em cópia temporária
fez o cliente indevido compilar para cada um de `MachineEpoch`, `TrustAttempt`,
`TrustOrigin`, `HostKey`, `HostKeyBlob`, `SeedTicket`, `SeedConsent`,
`IdentityConsent`, `ReplacementConsent` e `ResetConsent`. Na versão restrita o
cliente válido compilou e os 23 usos indevidos foram recusados.

No primeiro ensaio, a busca da chave ainda barrava o bilhete de outra Seed
mesmo sem a comparação do nome. O teste passou a usar duas Seeds com a mesma
chave. Também foi preciso abrir uma nova tentativa na janela fechada para
isolar a revogação da janela do descarte da pergunta pendente. Com esses
controles, as 31 mutações de comportamento falharam individualmente. Após
restaurar as proteções, passaram os 47 testes do pacote em Swift 6.2.4.

## Depois do parecer do PR

A base revisão anterior entrou por merge. Valem as decisões da seção 14 para a lista,
inclusive se a consulta nunca terminar. O ator da lista assume a busca depois
de gravar as Seeds. Nenhum texto, ação ou desenho de aviso mudou nesta rodada.

### Época do cadastro · P-031, P-035, P-036, P-128 · M1–M7, T34 e T37

O ator de confiança e a lista usam o mesmo cadastro local, separado do registro
de confiança. Cada nome normalizado ganha um UUID aleatório uma única vez.
`addManual` e `commit` reservam a época antes de publicar, inclusive para linhas
sem chave. `begin(for:scene:)` também cobre o primeiro contato. Uma Máquina manual sem
a pasta do cadastro já constitui vestígio. A lista sintética de demonstração não publica identidades.

Drafts recebe `attempt.machine`, `attempt.epoch` e o mesmo
`attempt.epoch.persistentID: UUID` para o vínculo de `DraftScope`. Não gerar
outro UUID, usar `hashValue` ou converter a chave em texto. O inicializador
de `MachineEpoch` é interno. Descrição, reflexão e depuração da época ocultam
o valor. Quem extrai o UUID bruto também precisa excluí-lo dos logs.

- A leitura e a substituição do cadastro são serializadas no processo.
  O primeiro arquivo completo é publicado com a pasta `registrations` em
  Application Support. Atualizações substituem `epochs` atomicamente. Ausência
  com vestígio ou conteúdo inválido indica dano. Leitura impedida produz
  `unavailableNow`. Erro antes da troca produz `writeFailed`. Depois, produz `published`. Nenhum desses erros
  emite uma época nova. Uma reserva pode sobrar se falhar a gravação posterior
  da lista ou da confiança. Não autoriza conexão e a repetição conserva o UUID.
- Redefinir só a confiança troca a geração das tentativas e preserva o cadastro.
  `invalidateForRemoval` exige a época vigente e só revoga após gravar a
  retirada. Readicionar o nome gera outra época. A remoção completa está em
  **Identidade da Máquina**.
- No Linux, um processo filho grava e termina. O pai abre o mesmo diretório e
  confere os 16 bytes do UUID. Faltam a integração com Drafts e Salvar, a
  interrupção durante a troca, perda de energia, proteção e restauração no
  aparelho. Para perda da pasta, valem as verificações de vestígios da parte B.
  O adaptador do app cifra e autentica o cadastro em disco.

### Publicações, recuperação e janelas · P-013, P-019, P-043 a P-046

- O bilhete recebe um número crescente na emissão. A resposta validada mais
  nova impede uma anterior de gravar, inclusive se a nova falhar na escrita.
  O número vale no processo, assim como os bilhetes. Uma fonte automática
  preserva a divergência e a proposta de uma Seed estabelecida. A janela da
  decisão deve estar viva. A da consulta pode fechar depois da publicação.
  A continuidade conserva a autoridade estabelecida mesmo sem a última chave
  confirmada por toque.
- Se falhar uma publicação automática divergente, o dono pode conferir por
  outro meio a chave já gravada da Seed e confirmá-la. Nenhuma chave nova
  ganha esse atalho. Na primeira inserção sem pins, só a mesma fonte com o
  mesmo conjunto pode repetir automaticamente. Uma resposta estabelecida
  válida pode recuperar ambos. Falha de rotação estabelecida continua exigindo
  fonte estabelecida. A falha antes da troca devolve `writeFailed` e para. Na próxima
  busca, `refreshRequired` pula o nome ainda bloqueado. Somente `mismatch`
  alimenta `changedSeeds`.
- Nomes numéricos e homônimos em domínios diferentes são publicados, cada um
  pelo DNS completo. O mesmo DNS repetido vira uma linha que não conecta e não
  publica chave. As demais linhas seguem. Ver **Identidade da Máquina**.
- P3-4 exige **UUID novo a cada abertura de janela**. Nunca usar o identificador
  persistente da cena do iOS. O ator conserva os identificadores encerrados até
  o fim do processo para impedir que tentativas atrasadas reabram a janela.

### Observações da interface no parecer

1. A consulta recebe o contexto da busca e a Seed. Acesso leva a janela em `begin` e
   passa `retry: true` a `verifySeed` no toque enquanto a repetição estiver disponível.
2. `MachineListState.seedIssues` conserva cada nome e seu `TrustError`, inclusive
   a chave apresentada em `mismatch` e a Seed que interrompeu a sequência.
3. `stale` invalida a operação. Reler antes de agir. Separar vencimento,
   confirmação anterior e mudança para a apresentação depende da integração
   com a decisão da janela. Não há autorização para repetir automaticamente.
4. Ao receber `waitingForDecision`, ler `TrustStore.pendingSeed` para identificar
   a Máquina e a janela. Se a pergunta já terminou, o valor pode ser nulo.
5. Para Máquina comum em conflito, consultar uma Seed estabelecida. Não usar
   confirmação de Seed como ação de manter a chave de uma Máquina comum.
   Uma nova ação sem promoção exigirá decisão de design e autorização própria.
6. `unreadable` identifica linha ilegível de fonte estabelecida, separada do
   conflito automático. `corrected` descreve a publicação atual. Manter esse
   aviso até a leitura depende de definir qual janela confirma a exibição.
   Ainda não existe consumidor de avisos.

### Prova adicional por mutação · PR

No Linux com Swift 6.2.4, cada defeito foi introduzido sozinho e retirado antes
do próximo. As lacunas de P2-8 foram testadas com os três defeitos do parecer.
A tabela inicial de 31 mutações refere-se à rodada anterior.

| Defeito reintroduzido | Teste que falhou |
| --- | --- |
| PR · Salvar espera a resposta da Seed | `savingSeedsReturnsWhileQueryNeverAnswers` |
| P2-1 · Fonte automática rebaixa a divergência | `automaticCannotDowngradeReplacement` |
| P2-1 · Fonte automática substitui a proposta | `automaticCannotDowngradeReplacement` |
| P2-2 · Resposta antiga restaura chave retirada | `delayedAnswerCannotRestoreRetiredKey` |
| P2-3 · A única Seed perde a saída por conferência independente | `failedAutomaticWriteCanRecoverWithoutRestart` |
| P2-3 · Outra tentativa igual não recupera o nome novo | `failedAutomaticWriteCanRecoverWithoutRestart` |
| P2-3 · Resposta diferente ocupa o nome antes da repetição | `unrelatedAnswerCannotConsumeInitialRetry` |
| P2-3 · Uma segunda divergência com falha impede recuperação | `secondFailedConflictStillAllowsIndependentRecovery` |
| P2-4 · Erro de escrita aparece como chave divergente | `writeFailureIsNotAnImpostorWarning` |
| P2-5 · Troca depende da janela que já publicou | `anotherWindowCanReviewCommittedPublication` |
| P2-6 · Rotação da última chave tocada reinicia o primeiro uso | `establishedContinuitySurvivesLastTouchedKeyRotation` |
| P2-7 · Rótulo numérico rejeita a resposta inteira | `unusualNamesCannotSuppressUnrelatedRotation` |
| P2-7 · Rótulo ambíguo recebe pins | `unusualNamesCannotSuppressUnrelatedRotation` |
| P2-8 · Omitir origem e data da gravação | `publicationPersistsSourceAndDate` |
| P2-8 · Abandonar a espera na outra janela | `discardedQuestionReleasesOtherWindow` |
| P2-8 · Fonte automática libera uma rotação estabelecida que falhou | `automaticCannotReleaseFailedEstablishedRotation` |
| P3-1 · Abrir o inicializador de MachineEpoch | `publicTrustClient` |
| P3-2 · Cancelar a espera junto com a tarefa que perguntou | `discardedQuestionReleasesOtherWindow` |
| P3-3 · Linha ilegível estabelecida admite confirmação automática | `malformedEstablishedReportCannotBeDismissedAsAutomatic` |
| Interface 2 · Apagar a causa individual | `discoveryRetainsIndividualCauses` |
| Interface 4 · Informar outra janela como dona da pergunta | `firstSeedIsSeparateFromManualAndRefusalStopsDiscovery` |
| Não gravar a época da Máquina manual | `manualAndReportedAreDurableBeforeFirstVisit` |
| Não gravar a época da Máquina reportada | `manualAndReportedAreDurableBeforeFirstVisit` |
| Aceitar tentativa com época de outro cadastro | `diskEpochSurvivesResetButNotReadmission` |
| Exibir UUID na descrição da época | `manualAndReportedAreDurableBeforeFirstVisit` |
| Gerar novo UUID a cada visita | `epochCrossesProcessBoundary` |
| Ignorar a falha ao gravar o cadastro | `failedRegistrationAndRemovalNeverReturnNewEpoch` |
| Usar cadastro vazio após erro de leitura | `unreadableRegistryNeverBecomesAbsence` |
| Manter a época ao remover | `diskEpochSurvivesResetButNotReadmission` |

Restauradas as proteções, passaram os 78 testes de Machines, com 23 usos
indevidos recusados pelo compilador no cliente externo.

### Descoberta depois de falha de gravação · P1-1 da rodada 2

A interface pública permanece igual. As regras abaixo valem para a consulta
injetada em `MachineList`, quando ela usa `verifySeed` e `commit`. O cache da lista
não dá autoridade para login ou troca.

| Situação na busca atual | Resultado |
| --- | --- |
| A gravação da chave, da confirmação ou da publicação falhou antes da troca | `writeFailed` interrompe a busca e preserva as linhas anteriores. |
| Uma publicação anterior falhou ao registrar as épocas ou gravar a confiança | Para os nomes com mudanças pendentes, `verifySeed` recusa o bilhete com `refreshRequired`. Registrar a causa e avançar para a próxima Seed, sem liberar o nome. |
| Outra Seed responde | A lista fica `ready`. Se a publicação estabelecida inclui o nome e chaves válidas, aplicam-se as regras de continuidade e divergência. Omitir o nome ou receber resposta automática não libera uma rotação estabelecida que falhou. |
| Ninguém responde após um bloqueio anterior | `failed(.trust(.refreshRequired), hasCache:)`, inclusive se todas estiverem bloqueadas. A VPN desligada tem prioridade. Recusa, dano e falha de gravação atual continuam interrompendo a busca pela sua própria causa. |

`seedIssues` conserva nomes e causas em ordem somente na busca atual, inclusive
se outra Seed responder. Uma nova busca limpa esses avisos já em `loading`.
Só uma divergência real alimenta `changedSeeds`. Nenhuma das duas falhas de
gravação sugere que a identidade mudou.

Para a futura tela, quando não houver resposta após o bloqueio, usar o título
**A lista não foi atualizada** e orientar **Ligue outra máquina de consulta
confirmada e atualize a lista.** Se todas as configuradas estiverem bloqueadas,
é preciso dispor de outra Seed estabelecida que possa publicar o nome e suas
chaves. Sem essa fonte, uma rotação estabelecida continua bloqueada. Repetir
a consulta por si só não dá autoridade. Na falha automática continuam valendo
as saídas específicas descritas acima. Este PR não inclui tela.

| Critério | Prova em Linux |
| --- | --- |
| W1, W2 | `writeFailureIsNotAnImpostorWarning` com rotação e primeira publicação. A atualização seguinte já usa a primeira Seed. |
| W3 | `currentWriteFailureStopsDiscovery` injeta falha ao confirmar a primeira Seed, gravar uma automática e gravar a primeira publicação da própria Seed. |
| W4 | `previousFailureSurvivesUnavailableAlternatives` repete com disco ainda indisponível e depois recuperado, com e sem cache. |
| W5 | `successfulFallbackDoesNotAuthorizeBlockedSeed` e `automaticCannotReleaseFailedEstablishedRotation` mantêm o nome bloqueado após resposta insuficiente. |
| W6 | `previousFailureSurvivesUnavailableAlternatives` e `allSeedsBlockedReportPreviousWriteInOrder` distinguem bloqueio anterior de ausência de resposta. |
| W7 | `previousFailureDoesNotMaskOtherCauses` cobre VPN, divergência real, recusa e dano. |
| W8 | `writeFailureIsNotAnImpostorWarning`, `previousWriteWarningBelongsOnlyToItsRefresh` e `discoveryRetainsIndividualCauses` conferem a duração, a ordem e as causas dos avisos. `supersededRefreshCannotEraseNewMismatch` cobre a resposta tardia. |
| W9 | Com as proteções, passaram os 84 testes. Cada defeito abaixo falhou isoladamente. Após a restauração, os 84 voltaram a passar. |

| Defeito reintroduzido | Teste que falhou |
| --- | --- |
| W1 e W2 · Devolver `writeFailed` no bloqueio anterior e interromper a busca | `writeFailureIsNotAnImpostorWarning` nas duas variantes |
| W3 · Avançar após `writeFailed` atual | `currentWriteFailureStopsDiscovery` nas três etapas |
| W6 · Perder a causa do bloqueio e informar ausência de resposta | `previousFailureSurvivesUnavailableAlternatives` com e sem cache |
| W7 · Dar prioridade ao bloqueio anterior sobre a VPN desligada | `previousFailureDoesNotMaskOtherCauses` |
| W8 · Manter o aviso anterior durante a busca seguinte | `previousWriteWarningBelongsOnlyToItsRefresh` |

### Avisos da busca · PR, rodada 3

- **P2-1.** A busca substituída perde a autoridade sobre as linhas e os avisos.
  Em `supersededRefreshCannotEraseNewMismatch`, a resposta antiga só chega
  depois que `acorn` diverge e `pine` responde na nova busca.
  Atribuir `seedIssues` antes de verificar o cancelamento apaga a divergência.
- **P3-1.** W8 reserva `seedIssues` à busca atual. Enquanto `loading` conserva
  as linhas, a tela pode manter a última divergência real junto delas até o
  próximo resultado. Não transportar `refreshRequired` de uma busca para outra.
  A apresentação desse histórico cabe à tela e não muda a decisão de login.
- **P3-2.** Mesmo depois de gravar um alerta `.conflict`, a repetição de uma
  publicação automática pode deixar `refreshRequired` ativo. Antes de orientar
  a ligar outra Seed, consultar `canRecoverSeed(_:key:)` com a chave salva.
  Se houver essa saída, oferecer a conferência independente descrita em N1.
  O alerta sozinho não autoriza a confirmação.
  `savedAutomaticConflictStillOffersIndependentConfirmation` verifica a saída
  após a repetição da publicação e a recusa da chave diferente.
- **P3-3.** A leitura do cadastro durante a publicação também pode falhar.
  Nesse caso a busca para com `unavailableNow`. Na próxima consulta,
  `refreshRequired` indica a publicação pendente, sem afirmar que a escrita
  falhou. Uma indisponibilidade temporária não autoriza redefinição.
- **P3-4.** Ao terminar com `failed(.trust(.refreshRequired), hasCache:)`,
  comparar os nomes com essa causa em `seedIssues` com todos os nomes de
  `editSeeds().names` da mesma configuração. Se todos estiverem nesse grupo,
  nenhuma Seed configurada está livre desse bloqueio. Caso contrário, distinguir
  as demais causas em `seedIssues` antes de orientar outra tentativa. Se a
  configuração estiver ilegível, não inferir que todas estão bloqueadas.

## Recuperação do cadastro · proteções antes do login

### Decisão da Seed · P-019, P-043 e P-044 · R04, T05 e T06

Em uma Máquina de consulta configurada, a composição pode perguntar
`TrustStore.canRecoverSeed(_:key:)` com a tentativa da janela e o blob salvo.
A resposta traz o `MachineID` da Seed que informou a divergência ou `nil`
quando não há saída por conferência independente. Vale após conflito
automático, inclusive quando a gravação dessa divergência falhou. Não pergunta
ao dono, não grava, não entrega bilhete e não permite login. Uma chave diferente
da salva, uma rotação estabelecida que falhou e uma indicação estabelecida
ilegível não dão essa saída. A decisão de promover uma Seed automática sem
conflito continua separada.

O valor é informativo. `requestSeedConfirmation` e `confirmSeed` reavaliam a
decisão, inclusive se aparecer outro aviso entre a consulta e o toque. Uma
publicação estabelecida com linha ilegível retira a saída pela falha automática
anterior e mantém o nome bloqueado. Acesso só volta a consultar com um novo
bilhete após a confirmação. Para uma Máquina comum, consultar a Seed estabelecida
sem oferecer promoção.

### Retirada da época · P-035 e P-036 · T34 e T37

A retirada da época revoga as tentativas, mas não conclui a remoção dos pins.
Se a gravação de uma rotação falhou, o bloqueio permanece mesmo após readicionar
o nome. Antes da remoção completa, que limpa os pins, só uma publicação
válida pode resolver a rotação. Uma chave retirada não volta a valer porque
mudou a época.

### Limites registrados do parecer de revisão anterior

- **P2-3.** A ordem dos bilhetes segue a emissão. Se o segundo responder
  primeiro e gravar depois do primeiro, pode restaurar uma chave aposentada.
  Acesso deve manter as consultas serializadas até resolver a ordem de respostas.
- **P3-1.** Cancelar a tarefa da pergunta enquanto a janela devolve recusa pode
  entregar `declined` a quem esperava em outra janela.
- **P3-2.** Interromper a criação inicial do cadastro pode deixar a pasta
  temporária. A leitura ignora o resíduo. A limpeza ainda está pendente.
- **P3-3.** Resolvido. Homônimos são Máquinas separadas, com o rótulo curto de
  `MachineListState.names(sessions:)`.
- **N3.** A releitura do cache durante a busca pode fazer as linhas reaparecerem
  e sumirem de novo após `unavailableNow` ou `corrupt`. A integração com a tela
  deve decidir o que mostrar durante essa transição.

### Provas da parte A

O teste da revisão anterior reproduziu P2-1 e P2-2 no código do PR.
N1 não compilava por ausência de `canRecoverSeed`. Com as correções, passaram
91 testes de Machines em Swift 6.2.4 no Linux. Cada defeito foi reintroduzido
isoladamente. Após a restauração, os 91 voltaram a passar.

| Defeito plantado | Teste que falhou |
| --- | --- |
| P2-1 · Conservar a saída pela falha automática depois do aviso ilegível | `unreadablePublicationSupersedesFailedAutomaticConflict` |
| P2-2 · Tirar o bloqueio junto com a época | `removingEpochAloneCannotReleaseFailedRotation` |
| P2-4a · Avançar a ordem dos bilhetes somente após gravar | `failedNewerWriteRejectsOlderTicket` |
| P2-4b · Autorizar a troca sem verificar o bloqueio da fonte | `blockedSourceCannotSpendPendingReplacement` |
| P2-4c · Deixar a fonte automática sobrescrever o aviso ilegível | `automaticAnswerCannotReplaceUnreadableWarning` |
| P2-4d · Permitir UUID repetido ou nome sem normalização | `duplicateEpochOrUnnormalizedNameIsRejected` nas duas variantes |
| N1 · Esconder a possibilidade de conferência | `recoveryIsPublicOnlyForSavedKeyAfterAutomaticConflict` |
| N1 · Oferecer a conferência para chave diferente da salva | `recoveryIsPublicOnlyForSavedKeyAfterAutomaticConflict` |

## Recuperação do cadastro de épocas · parte B

### Composição e fronteira de segurança

**O login continua desligado.** Ver a composição de produção e os limites de
validação no fim deste contrato. O app compõe uma vez
`TrustStore.shared(storage:directory:manual:cache:unlocked:hasDrafts:)` e fornece o mesmo ator a
`MachineStores`. A primeira chamada determina os serviços do processo.
Não existe adaptador padrão. A consulta síncrona de Drafts informa se há
qualquer vestígio, inclusive ilegível ou sem texto. Se não puder determinar
a resposta, lança erro. Não pode chamar de volta o cadastro enquanto ele
estiver sob exclusão. Machines não depende de Drafts.

O adaptador `TrustStorage` é uma fronteira de confiança. Por R03, deve autenticar
a instalação e o registro antes de devolver `verified`, manter marca independente
do registro e chave de integridade separada da dos rascunhos, exigir proteção
completa e excluir de backup a cada troca. Nunca gravar pins em claro. Um erro
de leitura lança erro. Ausência confirmada vem sem marca nem registro. Marca
sem registro, registro sem marca, dano, perda definitiva da chave ou instalação
incompatível impedem uso. `contentIdentity` deve ser uma identidade opaca,
estável para a mesma evidência e diferente para qualquer conteúdo danificado
distinto. Não incluir nomes nem dados brutos nos logs. `replace` é síncrona,
atômica e só retorna com a troca durável. Antes da troca, uma falha preserva
a versão anterior. Depois da troca, ver `published`.

A suíte de conformidade `TrustAdapterContract.verify` em
`Tests/MachinesTests/TrustAdapterContract.swift` recebe funções para preparar
estados numa instalação descartável e reabrir o adaptador real sem cache.
Reutilizá-la no Mac e verificar ali também autenticação, Keychain, atributos de
proteção, exclusão de backup e restauração. No Linux, `DiskTrustFixture`
grava somente marcadores sintéticos. Nem ela nem `TrustMemory` entram no produto.

### Leitura, pergunta e resultado · P-013, P-019, P-035, P-036, P-043 e P-044

1. Assinar `recoveryStates()` por janela. `RecoveryStatus.problem` é nulo se
   não houver impedimento. `unavailableNow` tem prioridade sobre dano no
   outro registro. Não oferecer redefinição. A composição chama
   `protectedDataDidChange()` ao desbloquear ou mudar o armazenamento para
   reler e publicar a transição, sem sondagem periódica. `damaged(.trust)`
   usa o texto de 11.3. `damaged(.trustAndRegistrations)` usa o de 16.1,
   mesmo quando só o cadastro está danificado. Com a lista das adicionadas
   também danificada, esse texto não promete as Máquinas.
2. Cadastro ausente só permite a primeira época se não houver pasta marcada,
   marca ou registro de confiança, Máquina manual ou rascunho. Erro ao verificar
   um vestígio impede criação. Arquivo ausente na pasta, bytes inválidos,
   nomes sem normalização e UUIDs repetidos são dano. Novas conexões e
   reconexões continuam bloqueadas. Sessões e visitas abertas mantêm a chave
   fixada no enlace e continuam abertas.
3. `requestReset(scene:ask:)` entrega o alcance à confirmação de **Redefinir
   confiança**. Não há redefinição em Ajustes nem em divergência de identidade.
   Comparar o conteúdo e o alcance depois do toque e sob exclusão na gravação.
   Uma autorização vale uma vez, por janela e geração. `reset` devolve o alcance
   concluído. `stale` exige reler e perguntar de novo, `declined` cancela,
   `unavailableNow` pede nova leitura e `writeFailed` mantém o bloqueio para
   nova confirmação. Nunca dizer que nada mudou após uma falha parcial.
4. Redefinir só a confiança mantém o cadastro e a revisão das visitas.
   **Exceção a R03 e ao critério 4**. Se o cadastro está danificado, a
   confirmação conjunta muda todas as épocas. Fora dela, só mudam a remoção
   completa e a troca confirmada por outro aparelho. Sob a mesma exclusão da leitura final, revogar tentativas,
   bilhetes e autorizações, copiar os bytes legíveis, apagar o cache, aguardar
   a confiança vazia durável e trocar atomicamente o cadastro por um dicionário
   vazio válido. A época nasce só no primeiro uso seguinte. Até a troca final
   o dano permanece observável após falha ou encerramento. Depois da troca a revisão muda, inclusive em erro de sincronização.
   Só declarar conclusão depois da barreira da pasta.
5. A pasta privada `recovery` recebe no máximo uma cópia com nome UUID
   exclusivo. No iOS, proteção completa e exclusão de backup na pasta e na
   cópia. No Linux, pasta 0700 e arquivo 0600. A próxima redefinição conjunta
   remove a cópia anterior antes de copiar o dano atual, inclusive se não
   houver arquivo a copiar. A origem danificada permanece intacta até a troca
   final. Uma redefinição só da confiança não toca nessa cópia.
6. Cada visita guarda `RecoveryStatus.revision`. A revisão muda só no sucesso
   da redefinição conjunta durante o processo. `currentEpochs()` devolve
   o mapa íntegro. `isCurrent(_:for:)` compara a época com a do cadastro.
   Ambos devolvem `nil` se a leitura do cadastro falhar ou ele estiver
   danificado. Desconhecido não significa cadastro vazio ou época vencida.

### Contrato com Drafts, Salvar, Editor e Remover · P-128 e T37

7. Antes de reservar e antes de publicar, Drafts e Salvar procuram tentativas
   incertas de todas as épocas pela Máquina (mesmo nome, mesmo ID do nó ou, sem ID
   em um dos lados, qualquer chave aceita) e caminho original ou destino resolvido,
   inclusive por alias. Uma pendência impede o envio só daquele
   arquivo. Se o próprio registro for ilegível e não revelar o destino, esse
   bloqueio não consegue identificar o arquivo. É o risco aceito.
8. Não apagar nem religar rascunhos. Drafts lista os de épocas anteriores
   para abrir o texto, copiar ou descartar. Registro ilegível aparece ao menos
   como origem desconhecida. Se o mapa for desconhecido, não classificar todos
   como antigos.
9. Descartar apaga só o texto quando houver tentativa incerta. Preservar a
   tentativa com marca de texto apagado, distinta de conteúdo vazio. O bloqueio
   de Salvar sobrevive ao reinício até gravar a resolução.
10. Verificar ou Abandonar exige toque numa nova visita autenticada com a
    confiança atual. Verificar remove só o temporário da tentativa e relê
    em conflito. Abandonar só após verificação inconclusiva. Não importar o
    texto antigo no editor automaticamente.
11. Durante o dano a visita aberta pode salvar com a época já capturada.
    Mudou a revisão da redefinição conjunta, a visita continua lendo, guardando
    rascunho e registrando o resultado de envio anterior, sem iniciar outro.
    Orientar a copiar e reabrir Arquivos.
12. Remover mantém os registros das outras épocas no bloco **Continua neste
    aparelho**. O código dos itens 7 a 9 e 12 está em Drafts. As provas integradas
    de G22, G23, H11 e T28 pertencem às fatias consumidoras.

### Provas da parte B · Linux, Swift 6.2.4

O teste da revisão anterior antecede a implementação. A primeira compilação
acusou ausência de `ResetScope`, `recoveryStatus()` e `ResetCheckpoint`.
A primeira série teve 100 testes verdes antes e depois das 16 mutações.
A segunda teve 101 antes e depois de outras duas, no fluxo de mudança do dano
e na reabertura do adaptador. O cliente externo recusou 26 usos indevidos.
As provas de morte usam
oito processos filhos terminados com `_exit` nos limites das quatro etapas.
O processo pai reabre o diretório, compara bytes e marcadores e repete a
operação quando a troca final ainda não ocorreu.

| Item e critério | Defeito reintroduzido ou condição verificada | Teste |
| --- | --- | --- |
| 1 · G19 | Tratar conteúdo inválido como falha passageira nas nove combinações | `oneProblemAndOneScope` |
| 2 · G19 | Exigir todos os vestígios juntos ou ignorar a pasta marcada, separadamente | `noEpochWithInstallationEvidence` |
| 2 · T01 | Permitir omitir o adaptador ou a consulta de Drafts, um por vez | `publicTrustClient` |
| 3 · G20 | Omitir a conferência depois do toque ou na gravação, uma por vez | `changingDamageRejectsConsent` |
| 3 · G20 | Inverter qual alcance troca o cadastro | `oneProblemAndOneScope` |
| 3 · G20 | Deixar de avisar a janela da mudança do dano durante a pergunta | `scopeChangeDuringQuestionPublishesNewProblem` |
| 4a · G21 | Manter aberturas, bilhetes e autorizações até depois da cópia | `failureAfterInvalidationCannotReviveAnOpeningOrTicket` |
| 4b · G21 | Pular a cópia e injetar falhas nos oito limites | `writeFaultLeavesARepeatableReset` |
| 4c · G21 | Omitir a gravação da confiança no coordenador ou no adaptador de teste, separadamente | `processDeathAtEveryBoundary` e `adapterContractOnReopenedFiles` |
| 4d · G21 | Trocar o cadastro antes de gravar a confiança | `processDeathAtEveryBoundary` |
| 5 · G21 | Acumular cópias em duas redefinições | `quarantineKeepsOnlyMostRecentDamage` |
| 6 · G19–G20 | Não mudar a revisão após a troca completa | `oneProblemAndOneScope` |
| 6 · G19 | Tratar épocas desconhecidas como lista vazia ou omitir o evento de desbloqueio, separadamente | `unlockRechecksAndStreamsWithoutReset` |

Não verificado em Linux: proteção de dados do aparelho, exclusão real de
backup, interrupção dentro da operação atômica do sistema de arquivos,
perda de energia, Keychain, SSH, interface e integração com as demais fatias.
Nenhum ID foi marcado como portado.

## Proteção no aparelho · correções antes do adaptador · P-013, P-035, P-036, P-043 e P-044

Estas regras complementam R03, R04, G19–G21 e T37. Vale o item 2 revisto
de `16-cadastro-danificado.md`.

- A1. Revogar aberturas e autorizações imediatamente. Só limpar os bloqueios
  dos nomes depois de gravar a confiança vazia. Se o dano desaparecer depois
  de duas falhas, a rotação ainda bloqueia a chave antiga no processo.
  Reiniciar antes de conseguir gravá-la continua sendo um limite. O mesmo
  erro poderia impedir gravar o bloqueio em separado.
- A2. A retirada da época não apaga a origem da falha automática. Readicionar
  permite a conferência independente da chave salva ou a repetição da primeira
  publicação pela mesma fonte com o conjunto exato. O bloqueio persiste até lá.
- A3. A suíte reabre dois danos distintos, substitui um registro com pins,
  procedência, alertas, lista, fonte e linha malformada e força falha antes e
  depois da troca. `DurableFile.replace` injeta quatro operações, em ordem de escrita,
  sincronização do temporário, troca e sincronização da pasta. Um erro na
  última indica `published`. A versão pode ter mudado. Matar o processo
  não prova durabilidade diante de perda de energia.
- A4. Uma única composição fornece o cache removível ao ator de confiança.
  `MachineStores` usa o mesmo controle. A remoção e a troca de geração são
  exclusivas com a publicação da resposta. O cache é limpo antes da confiança,
  mesmo na redefinição simples. Se isso falhar, confirmar de novo. Se a busca for descartada, o próprio ator refaz a consulta uma vez
  para as janelas ativas. Sem janela, a próxima assinatura começa a busca. A VPN desligada não recupera linhas
  esquecidas. Nenhuma lista em cache autoriza login.
- A5. A abertura seguinte ou a ação explícita
  `protectedDataDidChange(retry: true)` pode confirmar a mesma falha de
  leitura do cadastro ou de um vestígio manual ou de Drafts. A primeira
  falha impede o uso. Registrar apenas a identidade opaca do erro, sem nomes.
  O provedor `unlocked` deve confirmar o desbloqueio antes e depois de ambas
  as tentativas. Releituras automáticas usam o padrão `false`. A confiança
  e as chaves de Drafts nunca entram nessa regra. Se qualquer leitura voltar,
  descartar a autorização e reavaliar o alcance. Na troca final, mover o
  original ilegível inteiro para `recovery`, inclusive uma pasta no lugar de
  `epochs` ou um arquivo no lugar de `registrations`. Só então instalar o
  cadastro vazio. A confirmação não exclui Máquinas manuais ou rascunhos.

| Critério | Prova local |
| --- | --- |
| A1 e A2 | `failedResetKeepsRetiredKeyBlocked`, `readmissionKeepsAutomaticRecovery` |
| A3 | `adapterContractOnReopenedFiles`, `durableReplacementOrdersOperationsAndReportsCommit` |
| A4 | `resetDefeatsCacheAndSuspendedAnswer`, `processDeathAtEveryBoundary` |
| A5 | `twoDistinctUnlockedReads`, `noPromotionByPollingAndReadingReturns`, `trustReadFailureNeverBecomesDamage`, `unreadableOriginalSurvivesUntilSwap`, `processDeathAtEveryBoundary` |

Se houver queda entre mover o original e instalar o cadastro vazio, o nome
aleatório em `registration-move` identifica a única cópia a preservar na
repetição. `interruptionAfterMoveKeepsSoleOriginal` cobre esse intervalo.

## Composição de produção no aparelho · P-013, P-019, P-043, P-044, P-126 a P-128

Esta seção atualiza a composição do PR. O login permanece desligado: guardar
identidades não liga o acesso, e `MachineServices.access` continua nulo em Release
até a consulta real.
`DeviceStorage` em `ios/App/Protection` recebe o diretório da instalação, o
serviço local de Keychain e a leitura do desbloqueio. É a composição de
produção para iPhone e iPad. A primeira chamada de `TrustStore.shared` fixa
esses valores para todo o processo. Não misturar o serviço de teste com o do
app. Os testes criam e limpam um serviço sintético exclusivo por instalação.

`DeviceComposition.current` é o único lugar que escolhe a pasta e o serviço. A lista
e `DeviceEvents` pedem a confiança a ela. Seja quem for o primeiro, o processo usa a
pasta `protected`, as Máquinas manuais e o cache de `DeviceStorage`. As consultas, as
opções, os recentes e as teclas continuam em `Preferences`. Os exemplos de teste têm
pasta e serviço próprios.

**Bloqueado.** Antes do primeiro desbloqueio nada é lido, criado nem chamado de dano.
`recoveryStatus()` diz `unavailableNow`, a lista diz que não leu as Máquinas adicionadas
e adicionar é recusado. Para a tela, `DeviceEvents.locked` é um estado próprio: a última
tela fica como estava e `problem` guarda a última resposta com o aparelho desbloqueado.
Quando o problema passa, `DeviceEvents` chama `refresh()` da
lista uma vez (A4). Se outro problema continua, a lista íntegra volta a aparecer
abaixo dele.

**Sem migração.** O app nunca foi publicado nem entregue. Os builds de desenvolvimento
gravavam sem cifra `Preferences/manual` e `registrations/epochs`. Nada converte, lê ou
apaga esses arquivos. Qualquer um deles conta como dano até a pessoa redefinir a confiança,
também quando um build antigo roda depois deste. A redefinição guarda em `previous` só o
número, o tamanho e a data da última mudança de cada arquivo que existia, também dos que
estão dentro da pasta `registrations`, estes com o caminho relativo a ela. Essa data é a do
sistema, que nenhum app consegue restaurar. Um arquivo novo ou alterado volta a ser avisado.
A marca só é comparada por inteiro. A de um build anterior, sem os caminhos e com outra data,
não coincide com a nova e pede a confirmação mais uma vez. Enquanto isso o app cai no dano já previsto: a lista diz que não foi possível
ler as Máquinas adicionadas e que elas não foram apagadas, e adicionar é recusado. O
cadastro fica `unavailableNow` na primeira leitura e `damaged(.trustAndRegistrations)` depois
de Tentar de novo ou de reabrir (A5). A saída é Redefinir confiança
ou reinstalar. `Preferences/cache` desses builds é só ignorado, porque o cache se refaz.

### Identidade e autoridade

1. O adaptador vê apenas bytes. `TrustWire` converte as linhas, a origem e data,
   os pins com procedência por blob, os alertas e as linhas malformadas dentro
   de Machines. Só o ator interpreta um registro autenticado. O cache de
   apresentação nunca concede autoridade de login. Nenhum construtor de
   procedência ou de concessão está aberto. O segredo da confiança tem 256
   bits, fica em `WhenUnlockedThisDeviceOnly` com sincronização desativada e
   não é a chave de texto ou de índice. AES-GCM vincula o registro ao UUID
   da instalação. O cache, as Máquinas manuais e o cadastro de épocas usam
   chaves e domínios próprios. No iOS, sem `RegistrationProtection` a leitura
   e a escrita do cadastro falham. A cópia de recuperação preserva os bytes
   originais cifrados, mesmo quando o conteúdo autenticado é inválido.
2. A marca `installation` antecede a criação de dados e chaves. Só o contêiner
   comprovadamente limpo permite apagar os itens órfãos do serviço antes de
   inicializar. Sem marca, qualquer registro, cadastro ou vestígio anterior
   impede a primeira confiança. Ausência da pasta de rascunhos, pasta vazia ou
   somente temporários não contam como rascunho. Erro de leitura impede uso.

| Marca | Sem registro | Com registro |
| --- | --- | --- |
| Nunca gravada | Limpa | Dano |
| Gravando | Limpa, descartar eventual chave sem registro | Autenticar antes de completar a marca |
| Gravada | Dano | Exigir chave e autenticação da instalação |

3. O temporário recebe proteção completa e exclusão de backup, conferidas antes
   da publicação. Sincronizar arquivo, trocar e sincronizar pasta, também no
   cadastro e na cópia de dano. No iOS pedir `F_FULLFSYNC` no arquivo, com
   `fsync` quando a plataforma não oferece o pedido completo. Erro depois de
   trocar indica `published` e revoga versões, bilhetes e autorizações no ator.
   A tela relê o resultado. Não afirmar que a versão antiga permaneceu.
4. Apenas `errSecItemNotFound` entre duas leituras bem-sucedidas de um arquivo
   com proteção completa permite concluir que falta uma chave. Para confiança
   usar a marca, para Drafts o próprio `draft-ledger`. O cadastro usa a marca
   ou, quando ela falta, o próprio arquivo de épocas. Outro erro ou
   bloqueio exige nova tentativa. A exceção A5 nunca promove a leitura da
   própria confiança ou do material das chaves dos rascunhos a dano.
5. O mesmo UUID de Drafts permanece independente das duas redefinições.
   Um registro de confiança ilegível não impede abrir um rascunho já salvo.
   A lista
   de gerações reserva o próximo número antes de criar a chave de índice e a
   de conteúdo. Uma falha parcial deixa o número ocupado. Uma perda confirmada
   conserva o estado daquela chave e a chave sobrevivente. Só abrir geração nova
   depois de consultar as anteriores sem erros transitórios. Nunca reconstruir o
   UUID se houver um arquivo de rascunho.
6. A composição repassa a disponibilidade dos dados protegidos, as mudanças de
   armazenamento e a volta da cena a `protectedDataDidChange()`. Apenas o toque
   em Tentar de novo chama `DeviceEvents.retry()`. O botão aparece nos avisos de
   armazenamento, de identidades e das Máquinas adicionadas. Não encerrar Sessões
   abertas nem sondar periodicamente. Cada evento faz uma conferência
   da confiança, que lê o arquivo uma vez, ou duas se ainda não há cadastro: a
   ausência do cadastro só é aceita sem vestígio de confiança. O que ela anuncia depois é mostrado sem ler de novo. Só o
   primeiro evento depois de abrir ou de desbloquear pode conferir mais uma vez, se a
   confiança anunciar algo enquanto ele lê, e o primeiro de todos também confere ao
   começar a ouvi-la.
7. O aviso das Máquinas adicionadas só oferece adicioná-las de novo quando a
   lista está danificada e `recoveryStatus().problem` é nulo. Com a confiança ou
   o cadastro ilegíveis, com a lista sem leitura agora ou com o aparelho
   bloqueado, a gravação seria recusada. Pela mesma regra (`AddedNotice.canAdd`)
   o "+" fica desabilitado e o convite da lista vazia some.
8. A pasta protegida só conta como pronta depois de receber a proteção e de a
   pasta de cima ser sincronizada. Encontrá-la no disco não prova nenhuma das
   duas. Uma falha no meio repete os dois passos na próxima tentativa, e cada
   processo os refaz uma vez.
9. `DeviceEvents` termina toda releitura com o aparelho desbloqueado em
   `reread()` da lista, ou em `refresh()` quando algo estava impedido. `reread()`
   republica as Máquinas adicionadas e só consulta de novo se o cache mudou de
   revisão, como depois de uma redefinição que nenhum evento viu.
10. O aparelho pode bloquear no meio de uma gravação. `DeviceStorage` confere o
    desbloqueio logo antes de cada troca de arquivo e, se ele bloqueou, nada muda.
    Uma lista lida durante o bloqueio não aparece depois dele: até a primeira
    leitura completa, a janela fica com o que tinha (`DeviceEvents.holds`).
11. Uma marca `never` ao lado de um registro de confiança é dano. A redefinição
    só troca essa marca depois de publicar a confiança nova. Interrompida antes,
    continua dano e nunca volta às identidades antigas.
12. A evidência que a pessoa aprova inclui os arquivos em claro de um build
    anterior. Outro que apareça antes da gravação exige nova pergunta.
    `DeviceStorage` confere de novo ao gravar: se eles mudaram depois da última
    leitura, lança `TrustError.stale` sem trocar a confiança, e a tela pergunta
    outra vez. Compara ao começar e logo antes da troca. O que mudar depois disso
    não fica marcado como visto e volta a ser avisado. A lista
    guardada e, na redefinição só da confiança, os IDs dos nós já podem ter saído: a
    próxima consulta os refaz.
13. A pergunta só promete os rascunhos se todos podem ser abertos agora
    (`DraftStore.allReadable`). A conferência só lê: não cria chave nem geração.
    Com a pasta vazia, não consulta chaves. Um `draft-ledger` com 256 gerações ou
    mais é dano (`DraftLedger.limit`): cada número é uma chave perdida.
14. A pergunta pertence à janela, e não à tela que a mostra. Girar ou
    redimensionar troca uma tela por outra em qualquer ordem, uma ou mais vezes.
    Só responde não por conta própria depois de meio segundo seguido sem tela.
    Quando uma tela troca, a pergunta aberta é mostrada de novo na que ficou.

15. A trava de `DeviceStorage` pode esperar o disco. Só a esperam as filas de
    `TrustStore`, `MachineList` e `DraftStore`, a de `ProtectedFolder` e a de
    `DiskDesk`, que faz a separação quando não há `DraftStore` aberto. Nenhuma fila é chamada com a trava na mão.
    A preparação da pasta também tem a sua fila, a de `ProtectedFolder`: a tela
    fica livre, `DeviceEvents.start()` espera por ela e um bloqueio no meio
    descarta a resposta. Só `drafts()` e `hasDrafts()` ficam fora, porque são
    síncronos: quem os chamar não pode estar na principal nem numa tarefa. Uma tela
    ou tarefa usa `apart(_:)`, que espera na fila de `DiskDesk`. Provas:
    `aSlowSeparationLeavesTheRestOfTheAppRunning`,
    `aSlowProtectedFolderLeavesTheRestOfTheAppRunning`,
    `readingForRemoverLeavesTheRestOfTheAppRunning` e
    `theQueuesShareTheStorageWithoutStopping`, também com um e dois núcleos, e
    `SlowDeviceTests` no app.

### Provas e limites

A mesma fonte `Tests/MachinesTests/TrustAdapterContract.swift` integra o alvo
`TailtermTests` no projeto XcodeGen. O alvo também inclui `PlatformTests.swift`
de Drafts para repetir os vetores publicados com CryptoKit. O teste
`encryptedTrustContract` grava pelo ator, confere os campos, reabre o adaptador
e executa a suíte com dano, troca da identidade, marca ausente, chave perdida,
outra instalação, adulteração e falha anterior à troca. O teste de processo
`testReopenAtEachCommitBoundary` interrompe o app em um simulador descartável.
O ramo de teste só existe em Debug no simulador. O script de CI inspeciona o
binário Release do dispositivo, sem assinar, para recusar marcadores de testes.

| Critérios | Testes |
| --- | --- |
| 1–5, 11 e 12 | `opaqueRoundTripPreservesAllFields`, `publishedFailureRevokesOldTicketAndConsent`, `installationMatrix`, `missingMarkerRequiresProvedCleanRoot`, `proofOfMissingKeyRequiresBothProtectedReads`, `publicTrustClient`, `registrationEnvelopePreservesOpaqueDamageAndWaitsForKey`, `encryptedTrustContract`, `keychainClassIsLocalAndUnlockedOnly` |
| 6–8 | `generationReservedBeforeKeyCreationAndNeverReused`, `footprintIgnoresOnlyUnpublishedDrafts`, `deviceDraftCompositionReopensWithoutCache`, `draftSurvivesBothResets` |
| 9–10 | `replacementsProtectEveryNewFileAndSignalPostRename`, `unlockRechecksAndStreamsWithoutReset`, `startupRetriesOnlyOnAvailableEvents`, `postRenameResetFailureChangesVisitRevision` |
| Composição | `addedMachinesAndEpochsSurviveClosing`, `aLockedDeviceIsUnavailableAndNeverDamaged`, `aCleanDeviceOpenedLockedStartsNothing`, `filesOfADevelopmentBuildAreDamageAndStayInPlace`, `keepingIdentitiesDoesNotTurnOnTheLogin`, `onlyAReadableRegistryOffersToReplaceTheList`, `testAddingIsOfferedOnlyWhenItWorks`, `testPrivateFilesRoundTripAndRefuseStaleRecovery` |
| 13–14 | Verificação de Release em `ios/Scripts/check.sh` e limites abaixo |

**Risco residual.** Um arquivo autêntico anterior da mesma instalação pode ser
reposto. Não há contador no Keychain que possa divergir do arquivo numa queda.
Matar o processo não prova persistência diante de perda de energia. Em Debug no
simulador, a classe de proteção não é garantida pelo sistema. A suíte confere
o pedido real de proteção completa pelo inode antes e depois do rename e
relê a exclusão de backup. A prova de disponibilidade nesse ambiente combina
desbloqueio injetado e leitura real do arquivo. Em aparelho e em Release,
a publicação e a prova de disponibilidade exigem reler a classe completa. Só o aparelho confirma
o bloqueio físico e a retomada, o comportamento da proteção do arquivo, a
exclusão real de backup, o efeito de tirar o código e a reinstalação real.
Não usar esses testes como prova de login ou paridade de tela.


### Resultado da troca e recuperação · P-019, P-043 e P-044

- Antes da troca, `writeFailed` preserva o registro anterior. Depois do rename,
  `TrustError.published` indica publicação sem confirmação da sincronização.
  Interromper a abertura. Sob a mesma exclusão, o ator invalida as tentativas,
  versões, bilhetes e autorizações e relê o registro. Só os bloqueios resolvidos
  pelo conteúdo relido podem sair. Um registro diferente não libera uma rotação.
- Enquanto há uma barreira pendente, `state()` não entrega confiança utilizável
  e `recoveryStatus()` informa `synchronizationPending`. A operação seguinte
  ou Tentar de novo chama `TrustStorage.synchronize()` e relê sem repetir
  a gravação, a pergunta ou a consulta. No app, inclusive ao reabrir, a pasta
  deve ter sido sincronizada antes do uso. O controle em memória não comprova
  persistência depois de perda de energia.
- Se o cadastro também estava danificado e só a confiança foi trocada, o
  cadastro continua danificado e exige nova confirmação. Uma troca do próprio
  cadastro publicada com erro atualiza a revisão da visita e exige sincronizar
  as pastas antes de usá-lo. Só remover `registration-move` depois das duas
  barreiras. Sincronizar também a remoção.
- Falha ao descartar uma chave órfã impede uso. `state()` indica indisponibilidade
  e `RecoveryProblem.orphanKey` identifica a causa para a tela. Tentar de novo
  repete o descarte, sem oferecer redefinição por um bloqueio temporário.
- Uma leitura boa e desbloqueada invalida a marca de leitura anterior mesmo
  quando a abertura começou bloqueada. Antes de apagar a marca, gravar um
  conteúdo vazio durável. Se a remoção falhar ou for interrompida, esse arquivo
  não serve como primeira observação. Não continuar com uma leitura boa se nem
  a invalidação pôde ser gravada. Cada ação de tentar de novo deve ser
  encaminhada uma vez pela janela de origem, nunca replicada entre janelas.
- Quando a redefinição vence a consulta em andamento, a lista publica o estado
  sem aquela resposta e sai de `loading`, inclusive se a confiança falhar.
  A composição pode usar `refreshIfIdle()` depois de corrigir a falha.
- A escrita limpa o temporário mesmo após falha parcial. A próxima escrita
  na pasta recolhe apenas arquivos regulares com o padrão UUID seguido por
  `.staging` que não pertençam a outra gravação ativa. Não limpar os rascunhos
  nem abrir os bytes em quarentena. A identidade do original ilegível usa
  posição, inode, tamanho e data de modificação.
- **P3-4**. Se o sistema recusar também proteger ou mover a pasta que perdeu
  as permissões, o original permanece no lugar. Sem permissão para a troca
  não há como concluir a redefinição. Não contornar o sistema nem apagar o
  original. A recuperação de permissões de uma pasta em modo 000 no aparelho
  não foi demonstrada.

| Parecer | Prova |
| --- | --- |
| 91 P2-1 A e B | `automaticPublicationResumesWithOnlySync`, `successfulResetReleasesOnlySeed`, `publishedFailureRevokesOldTicketAndConsent`, `unrelatedDiskRecordCannotReleaseFailedRotation`, `rereadRetainsUnrelatedFailedRotation` e `TrustAdapterContract.verify` |
| 91 P2-2 a P2-4 | `oldReadMarkerCannotPromoteIsolatedFailure`, `interruptedMarkerDeletionDoesNotCountAsFailure`, `consentCannotMoveDifferentUnreadableOriginal` e `successfulResetReleasesOnlySeed` sem falha |
| 88 P3-2 e P3-3 | `recoveryIsPublicOnlyForSavedKeyAfterAutomaticConflict`, `savedAutomaticConflictStillOffersIndependentConfirmation` e `orphanFailureHasOneVisibleReason` |
| 91 P3-2, P3-3 e P3-5 | `resetDefeatsCacheAndSuspendedAnswer`, `quarantinePointerSurvivesFailedDirectoryBarrier` e `interruptedWriteCleansOnlyOwnStaging` |

## Proteção no aparelho, rodada 3 · P-013, P-019, P-043, P-044, P-126 a P-128

### Ordem, escopo e textos para a tela

Uma pergunta por vez. O primeiro passo é recuperar a confiança ou o cadastro.
Só Adicionar máquina oferece substituir a lista manual. Só abrir um arquivo ou
os rascunhos guardados oferece separar os antigos. Cancelar termina aquela ação.
Nenhuma confirmação inicia a próxima. Esta rodada entrega os estados e as ações
da composição. PP1 a PP6 são verificações das telas.

1. `requestReset` entrega `ResetQuestion` com alcance, `manual` e `drafts`.
   Cada registro pode estar íntegro, sem leitura agora ou danificado. Uma
   mudança de estado no toque ou na gravação invalida a autorização. Reler e
   perguntar de novo. O dano comprovado da lista conta como vestígio presente.
   Se a pasta do cadastro sumiu e não foi possível ler um vestígio, vale A5
   somente para decidir sobre o cadastro. Essa espera nunca autoriza substituir
   a lista ou separar rascunhos. Com o cadastro presente, falhas dos outros
   dois registros não impedem redefinir a confiança.
2. Na pergunta, substituir a promessa sobre Máquinas manuais por “As opções
   continuam. A lista das máquinas que você adicionou já está ilegível e não
   muda agora.” ou “As opções continuam. A lista das máquinas que você
   adicionou não pôde ser lida agora e não muda.” Com a lista ilegível, usar
   “e as que adicionar de novo à mão”. Com rascunhos indisponíveis ou
   danificados, dizer “Pode haver textos não salvos que não abrem agora. Nenhum
   é apagado.”
3. Observar `DeviceEvents.shared.preparation`. Manter a última tela
   durante o bloqueio. Uma tentativa ativa e desbloqueada pode produzir “O
   Tailterm não conseguiu preparar o armazenamento”. Só ENOSPC ou o erro
   equivalente do Cocoa dão “Falta espaço neste aparelho. Libere espaço e tente
   de novo.” Nos demais casos, “Suas máquinas não podem ser lidas agora. Se
   continuar, bloqueie e desbloqueie o aparelho.” Oferecer Tentar de novo
   (`retry()`). Desbloquear e voltar ao app também tentam. Não oferecer
   redefinição, exibir caminho nem registrar a mensagem do sistema.
4. Com `manualCondition == .unavailableNow`, mostrar “Não foi possível ler as
   máquinas que você adicionou” e “Elas não foram apagadas.” com Tentar de
   novo. Dano comprovado exige perda da chave entre duas leituras protegidas,
   falha de autenticação, arquivo curto ou conteúdo autenticado inválido.
   Mostrar “A lista das máquinas que você adicionou está ilegível” e “Para
   usá-las, adicione-as de novo.” com Adicionar máquina. Se a confiança ou o
   cadastro também estiverem danificados, usar “Primeiro, redefina a confiança.”
   sem ação.
5. Usar `addManual(_:confirm:)`. Perguntar “Substituir a lista ilegível?” e
   “O Tailterm não consegue mais ler as máquinas que você tinha adicionado.
   A nova lista começa com {máquina}.” com Cancelar e Substituir. A composição
   relê o original, guarda seus bytes cifrados em `manual-recovery` e publica a
   lista já com a Máquina registrada. Não instala lista vazia. A autorização
   não serve para outra janela ou outro conteúdo.
6. A marca “gravando” nunca publica confiança. A troca de `trust` é o ponto de
   publicação. Na adição manual, uma barreira pendente apenas no cadastro
   significa que a lista não mudou. Só depois de trocar a lista,
   `DurableFile.Failure.published` pede “Falta concluir a gravação” e
   “{máquina} pode já estar na lista. Tente de novo para confirmar.” Manter o
   campo digitado e oferecer Tentar de novo e Fechar. Com esse nome no campo,
   Cancelar e arrastar a folha fecham sem perguntar, porque ele pode já estar
   salvo. Com outro nome, a pergunta continua.
   Se outra janela concluir a gravação e o nome estiver na lista, a folha
   mostra “{máquina} já está na lista.” no mesmo lugar do aviso e anuncia a
   mensagem com VoiceOver. Fechar dispensa confirmação. Se a lista passar a
   ser outra, sem esse nome, vale o que se vê nela. Se ficar ilegível antes de
   a gravação terminar, o aviso “Falta concluir a gravação” continua. Cancelar a
   troca da lista ilegível devolve o foco ao campo. Repetir sincroniza a pasta antes de confirmar o nome presente, sem duplicação. A lista lembra
   os nomes pendentes (`isListed`), então vale redigitar, fechar a folha ou usar
   outra janela. Se outra janela trocou a lista ilegível antes, mostrar “A lista
   mudou enquanto você editava” e “Nada foi substituído. Tente de novo para
   adicionar {máquina}.” só com Tentar de novo, sem apagar o nome. Os três
   avisos rolam até ficar à vista, sem abrir o teclado, e o título recebe o foco
   do VoiceOver depois que o alerta sai da tela. A ordem de leitura do VoiceOver
   ainda precisa de um aparelho.
7. Uma resposta anterior à redefinição mantém “Buscando a lista de máquinas…”
   até a nova resposta ou até o motivo de falha já previsto. Só consulta
   válida sem linhas dá “Nenhuma máquina ainda”.

8. Se a pasta `registrations` sumir com a lista manual válida, nada pode ser
   adicionado e a tela oferece Redefinir confiança. A redefinição cria um
   cadastro novo e não toca no arquivo da lista. As Máquinas continuam lá e
   perguntam a identidade de novo.

**Roteiro do aparelho.** Pendente, só um aparelho prova:

1. No iPad, com o aviso de dano na tela, girar e tocar em Redefinir confiança.
   A pergunta abre. Repetir ao redimensionar a janela.
2. Girar o iPad com a pergunta aberta, uma vez e depois duas vezes seguidas. Ela
   volta sozinha, e Cancelar e Redefinir confiança respondem.
3. Ao adicionar com a lista ilegível, o VoiceOver lê o título do aviso depois que
   o alerta fecha, e de novo se a tentativa seguinte falhar.
4. Com a gravação pendente, arrastar a folha para baixo fecha sem perguntar.
5. Com VoiceOver, concluir a gravação em outra janela. A folha aberta mostra
   e anuncia “{máquina} já está na lista.” e o foco fica no aviso.

### Mapa dos testes e mutações

| Critério | Teste ou verificação |
| --- | --- |
| Telas 11.3, 19.1–19.3 e 19.6 | `oneProblemAtATimeAndOnlyDamageOffersTheReset`, `theNoticePromisesOnlyWhatCanBeRead`, `theQuestionNeverPromisesWhatCannotBeRead`, `declinedFailedAndChangedResets`, `anUnfinishedWriteIsNotTheSameAsNone` e `ProtectionUITests` |
| Uma só recuperação da lista manual | `onlyAReadableRegistryLetsTheListBeReplaced`, `aLockedDeviceIsUnavailableAndNeverDamaged`, `examplesOfTheNotices` |
| Cadastro ausente, lista válida | `losingTheRegistrationsKeepsTheAddedMachines` |
| P2-1 | `markerIsNeverATrustPublication` nas quatro operações e `encryptedTrustContract` com a primeira Seed no simulador |
| PR1–PR5, P2-2 | `resetQuestionRechecksBothNeighbours`, `damagedManualIsEvidenceAndResetLeavesItAlone` |
| PR6, PR13–PR15, P2-7 | `interruptedSeparationPreservesEveryByte`, `listingFailureNeverGrantsSeparation` |
| PR7–PR9, P2-5, P3-8 | `startupWaitsForActiveUnlockAndPublishesRecovery`, `startupRetriesOnlyOnAvailableEvents` |
| PR10–PR12 | `manualDamageRequiresProofAndPreservesOriginal`, `secondWindowCannotReplaceFirstAnswer`, `recoverOnlyDamagedManualFile` |
| PR16–PR18, P2-3 | `oneDraftWriterForTwoWindows`, `openingAnotherWindowKeepsActiveDraftStaging`, `editorMovesToFreshWriterAndKeepsKnownUncertainty`. Risco aceito e ações do Editor em [Drafts](../Drafts/README.md) |
| PR19, P2-6 | `discardedSearchRestartsInNewWindow`, `activeWindowRefreshesOnceAfterReset` |
| PR20–PR21, P3-9 | `registrationOnlyPublicationDoesNotReportNewName`, `manualRetryMustCompleteBarrier` |
| Parecer do 95, 1 | `oneProblemAtATimeAndOnlyDamageOffersTheReset` |
| Parecer do 95, 2 e 7 | `addingNeverHidesOtherDamage` |
| Parecer do 95, 3 | `manualRetryMustCompleteBarrier`, `publishedReplacementReachesTheWindow` |
| Parecer do 95, 4 | `anUnfinishedFolderIsFinishedByTheNextAttempt` |
| Parecer do 95, 5 e 13 | `unlockingShowsAnIntactListBelowTheDamage`, `tryingAgainReadsTheTrust`, `onlyTryingAgainConfirmsUnreadableRegistrations`, `lockingDuringAReadingIsNotAProblem` |
| Parecer do 95, 6 | `filesOfALaterDevelopmentBuildAreNoticedToo` |
| Parecer do 95, 8 | `markerIsNeverATrustPublication`, `encryptedTrustContract` |
| Parecer do 95, 9 | `rereadAsksAgainAfterAnUnseenReset` |
| Parecer do 102, 1 | `aClosedWindowIsNeverAsked` |
| Parecer do 102, 2 | `aStorageThatComesAndGoesIsNotReadForever` |
| Parecer do 102, 3 | `aListFromTheLockIsNotShownAfterUnlocking`, `lockingDuringAReadingIsNotAProblem` |
| Parecer do 102, 4 | `lockingInTheMiddleOfAWriteChangesNothing` |
| Parecer do 102, 5 | `declinedFailedAndChangedResets` |
| Parecer do 102, 6 | `editingDoesNotTurnAnUnfinishedAdditionIntoADuplicate` |
| Parecer do 102, 7 | `aConflictKeepsTheTypedName`, `ManualNoticeUITests` |
| Parecer do 102, 8 | `theQuestionNoticesAFolderOfDraftsThatDoesNotOpen` |
| Parecer do 102, 9 | `addedMachinesStayApartFromWhatAQueryReports` |
| Parecer do 102, 10 | `aReadingAcrossTheResetForgetsTheRows` |
| Parecer do 102, 11 | `anInterruptedResetNeverBringsTheOldIdentitiesBack` |
| Parecer do 102, 12 | `aLaterFileNeedsItsOwnAnswer` |
| Parecer do 102, 13 | `finishingASeparationTellsTheOtherWindows` |
| Parecer do 102, 14 | `aRefusedResumeLeavesTheFirstWindowAlone` |
| Parecer do 102, 15 | cenário `draft-protection` de `test-ci.sh` |
| Segundo parecer do 102, 1 e 2 | `aConflictKeepsTheTypedName`, `editingDoesNotTurnAnUnfinishedAdditionIntoADuplicate`, `ManualNoticeUITests` |
| Segundo parecer do 102, 4 | `turningTheDeviceNeverRefusesTheReset`, `ProtectionUITests` |
| Segundo parecer do 102, 5 | `aFileThatComesDuringTheResetNeedsItsOwnAnswer` |
| Segundo parecer do 102, 6 | `rewritingAnOldFileNeedsItsOwnAnswer` |
| Segundo parecer do 102, 7 | `theQuestionNeverPromisesAnUnreadableDraft` |
| Segundo parecer do 102, 8 | `eachEventReadsTheTrustOnce` |
| Segundo parecer do 102, 9 | `editingDoesNotTurnAnUnfinishedAdditionIntoADuplicate` |
| Terceiro parecer do 102, 1 | `onlyAContinuousAbsenceAnswersNo`, `theOpenQuestionComesBackAfterTurning`, `ProtectionUITests` |
| Terceiro parecer do 102, 2 | `aFileThatComesDuringTheWriteNeedsItsOwnAnswer` |
| Terceiro parecer do 102, 3 e 6 | `whatIsKnownOfAnUnfinishedNameFollowsTheList` |
| Terceiro parecer do 102, 4 | `anAnomalousLedgerDoesNotHoldTheStorage` |
| Terceiro parecer do 102, 7 | `theQuestionNeverPromisesWhatCannotBeRead` |
| Terceiro parecer do 102, 8 | `whatIsKnownOfAnUnfinishedNameFollowsTheList`, `ManualNoticeUITests` |
| Quarto parecer do 102, 1 | `theLastGenerationIsNeverSpent`, `theLastGenerationKeepsTheGoodTexts` |
| Quarto parecer do 102, 2 | `aReplacementInAnotherWindowGivesTheTextBack` |
| Quarto parecer do 102, 3 | `aSecondSheetKnowsTheUnfinishedName` |
| Design do 102: maior texto do sistema e cor da ação | `testOtherStatesAndSizes`, `testResetKeepsTheAddedMachines` |
| P2-4 | `pendingRegistrationBarrierRevokesOldOpenings` para barreira e revogação em mutações separadas, `failedReadMarkerInvalidationBlocksUse`, `concurrentReplacementKeepsActiveStaging` |
| P3-1, P3-2, P3-4, P3-7 | `successfulFileReadInvalidatesMarkerEvenWhenKeyIsBusy`, `deviceDraftCompositionReopensWithoutCache`, `firstRegistrationReapsOnlyItsReservedStage`, `firstRereadFailureDoesNotStrandAutomaticConflict` |
| P3-3, P3-6 | `ios/Scripts/test-ci.sh` injeta cada marcador de teste no binário sintético. As seções anteriores descrevem a autenticação de produção. |

Em Linux, definir TMPDIR em uma pasta privada no disco e executar
`python3 contracts/Machines/mutations.py Machines` e o mesmo comando com
`Drafts`. A cópia isolada compila uma vez por pacote. Cada processo habilita
um único defeito. Controles antes e depois exigem sucesso. Erro de compilação,
ausência de teste e estouro de tempo não contam como detecção.

**Limites.** P3-1, se o sistema recusar inclusive a invalidação da marca de
leitura, o uso fica bloqueado e uma abertura fria pode reencontrar a marca
antiga. P3-4, só a pasta temporária com sufixo reservado é recolhida. Não é
seguro apagar um UUID avulso do formato anterior. P3-5 fica para a decisão de
migração de formato e volta de versão. A confiança autentica o UUID, os
registros locais autenticam a finalidade com chaves distintas. A troca de
marca por redefinição não invalida arquivos locais autênticos antigos.
Uma versão futura pode parecer dano a uma anterior. Não há proteção contra
reposição de um arquivo antigo autêntico. O simulador não comprova bloqueio,
proteção efetiva, backup, reinstalação, perda de energia ou comportamento do
Keychain em aparelho físico.

## Identidade da Máquina

Vale a decisão de identidade, revisões 5 e 6 (regras 1 a 13). Onde uma seção anterior falar em
nome normalizado pelo primeiro rótulo, vale esta.

**Forma canônica.** `Directory.CanonicalName` é a única. Só ASCII, minúsculas, sem o ponto final. Um DNS
completo termina em `.ts.net`, um nome curto não tem ponto, um endereço é um IPv4 da tailnet. `MachineID`
só nasce dela, na consulta, no cadastro manual e nas Seeds. Confiança, Opções, Recentes, rascunhos e
cache usam o `MachineID` inteiro. Nome curto, IP e DNS completo digitados são entradas separadas, sem
cópia de confiança. O nome curto serve só para mostrar.

**Linhas.** `Machine.id == nil` é uma linha que não conecta e não tem Opções nem Recentes. `problem` dá o
motivo (`.invalidName`, `.repeated`). Um nome que só erra nas pontas, como um espaço, conta como repetição do certo e,
sozinho, continua inválido. O `rowID` é a posição estável. `MachineListState.nameless` conta as sem nome
legível. `names(sessions:)` diz se há repetição, dá o rótulo curto e, em `named(_:)`, as que já têm o nome.

**ID do nó.** Entra no cadastro só quando uma Seed confirmada publica a chave vigente, e só depois de a chave estar gravada. Dois IDs para a mesma
época anulam a evidência. O ID sai do cadastro antes da chave com que veio, na remoção e na redefinição só da confiança
(`aNodeNeverOutlivesItsKey`). O ID nunca dispensa pergunta nem autoriza conexão. Ele só decide se a troca
confirmada conserva a época e reconhece um envio feito com outro nome.

**Vínculo da Seed.** `TrustSnapshot.links` liga a Seed digitada pelo nome curto ao DNS completo quando
**outra** Seed confirmada publica, para uma única linha com esse nome, a chave que a pessoa confirmou
nela. `Self` não vincula. A publicação da outra passa a valer também para o nome curto, e R04 o libera.
Um vínculo novo encerra a busca em andamento, também a que ainda não mostrou a chave da Seed, e renova o cache.

**Troca.** `requestReplacement(_:drafts:ask:)` entrega `keepsEpoch`, `hasOptions` e `hasDrafts`.
`replaceIdentity(_:drafts:)` recusa com `stale` se algo mudou. Uma única gravação do registro decide.
Com outro ID, ou sem ID, ela leva a sucessão da época, e `Settlement` zera as Opções e muda a época antes
de qualquer leitura seguinte, no mesmo processo ou no próximo. Quem lê Opções e épocas passa por ele. Quem lê
durante a gravação vê tudo como antes e não encerra a troca.

**O que foi lido para uma Máquina não serve à próxima.** `IdentityMark` acompanha cada linha da lista e cada
`OptionsDraft`: diz qual máquina tinha o nome e quantas vezes ele mudou de mãos neste processo. Acesso passa a da linha
a `begin(for:scene:as:)`, e uma linha lida antes da troca, ou sem marca, recebe `stale` em vez de entrar com o
usuário da antiga. As linhas de `added` também a levam. `begin(for:scene:)`, sem marca, é só para nome que nenhuma
linha mostrou, como o de uma Seed. `Target` não tem marca padrão: quem monta um a partir de uma linha passa a dela.
Opções e marcas são lidas cada uma por si: com Opções ilegíveis a linha ainda abre e entra em Recentes, e
`knowsOptions` falso diz que `loginUser` é só o padrão. A lista se relê em todo `.replaced`.
Opções e Seeds abertas antes de outra janela salvar recebem `StorageFailure.stale`. Repetir nunca resolve: a tela
diz que a lista ou as opções mudaram e oferece abrir as atuais. `.removed`, em `editOptions` e em `save`, diz que a
Máquina saiu deste aparelho: nada é gravado para ela. Tirada só da lista manual, ela não saiu.

**Remoção.** `MachineList.removal(of:)` diz o que a consulta disse da Máquina, quem respondeu e quando, e se ela é
Seed (`SeedRole.names` são todos os nomes dela na lista de Seeds, `isOnlySeed` se não há outra Máquina ali).
`isAllowed` só vale sem papel de Seed e com `.omitted`, `.neverReported` ou `.withoutIdentity`:

| `presence` | Quando | Remover |
| --- | --- | --- |
| `.neverReported` | Só digitada, nenhuma consulta a citou | sim |
| `.omitted` | A última resposta completa de Seed confirmada não a citou | sim |
| `.withoutIdentity` | Essa resposta a citou sem chave SSH. A folha nunca diz que ela não apareceu | sim |
| `.reported` | Uma resposta válida trouxe uma chave para ela desde então, de qualquer Seed, com ou sem linha. Ou a lista ainda mostra a linha, como `Self` sem chave | não |
| `.unknown` | Falta uma resposta completa de Seed confirmada. Só cabe Tirar da lista manual | não |

`Peer` de tipo inválido, com uma entrada que não é objeto ou com uma Máquina sem nome legível, não é resposta
completa, nem a que traz um `BackendState` diferente do texto `Running`. O nome de `Self` não conta: é quem respondeu. `removeManualMark(_:)` tira só
a marca que a folha mostrou. `remove(_:drafts:beginning:)` confere tudo, espera `drafts`, confere tudo outra vez e
apaga Opções e Recentes. Depois marca o nome como removido, tira pins e vínculos, encerra a época e, por último, tira a
marca manual. Conferir e apagar é um passo só, sem espera e sem gravação de outra janela no meio. A chave antiga nunca
serve a uma época nova. Uma falha pode deixar a marca manual na lista até o próximo toque em Terminar remoção.
O cadastro marca o nome como removido antes de tratar o cache. Até um toque ou uma Seed confirmada, chave de
Seed não confirmada não é aceita nele.

`TrustError.stale` diz sempre que nada além dos rascunhos foi apagado. Se `drafts` não chegou a ser chamado, nada foi.
Se foi, vale o que `removeAll` devolveu: esses textos já saíram. `beginning` roda antes da primeira mudança do resto e sob todas as travas: só anota. Chamar dali `currentEpoch`, a
lista ou a confiança derruba o processo.

Uma gravação que ficou sem confirmação (`DurableFile.Failure.published`) se conclui de dois jeitos: Tirar repete
`removeManualMark` com a mesma folha, e Remover pede uma `removal(of:)` nova antes de repetir.

**Cache durante a remoção.** Remover invalida a geração da consulta em andamento e retira a Máquina da
resposta que será guardada. Essa troca também é necessária se a última resposta ficou só em memória,
porque uma resposta anterior ainda pode incluir a Máquina no disco. Se o cache estiver ilegível ou não
puder ser regravado, a remoção tenta descartá-lo por inteiro. Se o descarte falhar, tenta gravar a
invalidação que faz o app ignorar o arquivo antigo na abertura seguinte. Se as duas operações falharem,
`CacheRemovalFailure.invalidationPending` mantém a folha em `.cachePending` com Fechar e Terminar
remoção. A folha informa que parte dos dados pode já ter sido apagada e falta gravar a mudança na lista.
Mesmo nessa situação, a marca persistida da remoção impede que a linha reapareça a partir de uma
resposta guardada ao reabrir sem rede. A marca manual só sai se Tirar da lista manual for usado
em outra janela ou quando Remover chegar a esse passo.

**Quem é a Máquina.** `standing(of:)` dá época, ID e chaves aceitas da visita, e `roster()` dá as de todas as
cadastradas e quais a lista mostra. `nil` é desconhecido, nunca vazio. São a entrada de Drafts. `isDisputed` diz que
dois aparelhos usaram o nome com a mesma chave nesta época. Aí nenhuma verificação conclui sozinha. Salvar deve
pedir um `standing(of:)` novo logo antes de `beginSave` e de `markPublishing`, sem reaproveitar um anterior.

**Para as próximas fatias**

- `MachineList.reopening` (PR) compara identidades em particular. Com esta base, basta igualdade de
  `Machine.id`, e `TrustSnapshot.links` quando um dos lados é uma Seed por nome curto.
- `ReplacementPrompt`, `Removal`, `MachineStanding` e `MachineRoster` não têm construtor público.
- **Tentar de novo** (`ConnectionWindow.retry`) ainda procura a Máquina pelo nome curto e pode abrir a homônima.
  A correção é do PR. É condição para ligar o login.
- Se o tailnet mudar de nome, as Seeds curtas já vinculadas passam a discar o DNS antigo. É preciso cadastrar
  uma pelo nome novo.
- Um arquivo de épocas do formato antigo é dano. O app não foi publicado, então não há migração.
- Um registro de confiança de versão anterior também fica ilegível e pede Redefinir uma vez. Nada é apagado antes do toque.

| Critério | Provas |
| --- | --- |
| 3, 14 · marca manual e remoção | `theManualMarkGoesAloneAndNothingElse`, `onlyAConfirmedWholeAnswerShowsAnOmission`, `aSearchThatNamesItBeforeTheLastTouchCancels`, `aSeedLeavesTheSeedsFirst`, `interruptedRemovalIsFinishedByRemovingAgain` |
| 4 · vínculo | `onlyAnotherConfirmedSeedWithTheSameKeyLinks`, `linkedSeedIsBlockedAndReleasedByTheOther`, `linkEndsTheSearchInProgress` |
| 1 · Opções | `optionsOfAShortNameReachNoHomonym`. As do nome curto não passam a nenhuma homônima |
| 5 · troca | `aReplacementStillToSynchronizeIsFinishedLater`, `optionsOfTheNewMachineSurviveAReset`, `resetAndOptionsDoNotWaitForEachOther`, `onlyTheSameNodeKeepsTheEpoch`, `interruptedReplacementIsAllBeforeOrAllAfter`, `nothingIsWrittenWhenWhatWasShownChanged`, `resetFinishesWhatAReplacementLeft` |
| 8 · ID do nó | `onlyAConfirmedSeedVouchesForANode` |
| 10 · nomes | `aRepeatedNameHasAShortLabelThatTellsItApart`, `withoutOneDifferentPartTheLabelIsTheWholeName` |
| 13 · nome removido | `removalErasesAllAndAsksAgainAsFirstContact`, `aConfirmedSeedBringsTheKeyBack` |

| Duas janelas | `twoWindowsFollowTheRules` (gerado, contra o modelo `Rules`), `readingOptionsDuringAReplacementDoesNotEndIt`, `aLateRemovalErasesNothingThatAnotherWindowMade`, `aRemovalStopsWhenAnythingShownChangesInTheWait`, `whatArrivesDuringTheErasingComesAfterIt` |
| 11 · o que é informada | `namedWithoutAKeyIsNotInformed`, `anotherPresenceIsAChange`, `onlyAKeyOrAListedRowInforms` |

### Lê, espera e depois grava ou apaga

Todo ponto do pacote com essa forma, e o que o protege de uma janela atrasada.

| Ponto | Espera | Proteção |
| --- | --- | --- |
| `TrustStore.remove` | `drafts` | Compara a folha inteira outra vez e apaga no mesmo passo: `mark`, `addition` e `sighting` distinguem o que saiu e voltou |
| `removeManualMark` | A folha aberta | Só a adição manual que a folha mostrou, na mesma identidade |
| `requestReplacement`, `replaceIdentity` | `drafts`, `ask` | Publicação, versão, época e prévia iguais. Grava sem suspender |
| `Settlement` durante essa gravação | A gravação, em outra thread | `writing`: quem lê não encerra a troca. Opções salvas nesse instante são da máquina antiga e saem com ela |
| `verifySeed` | Login, pergunta | Época, geração, versão dos pins e `search`. Depois da releitura, a gravação da primeira Seed só começa se a janela estiver ativa, a tarefa não estiver cancelada, a Seed continuar na lista e a consulta ainda estiver no prazo. Um vínculo novo ainda pode retirar o bilhete sem descartar a chave aceita |
| `commit` | Consulta | Bilhete gasto uma vez, versão da Seed, ordem da resposta. Vínculo e remoção anulam os bilhetes |
| `requestSeedConfirmation`, `requestIdentityConfirmation`, `acceptIfUnpinned` | Pergunta | Época, versão e chave conferidas depois da resposta. A remoção cancela a pergunta |
| `requestReset`, `reset` | Pergunta | Mesma evidência e geração, sem suspender até a troca |
| `MachineList.addManual`, `replaceManual` | Pergunta sobre a lista danificada | Mesma evidência do dano. `TypedNames` faz uma mudança por vez, qualquer que seja o ator |
| `MachineList.save(OptionsDraft)`, `save(SeedDraft)` | A folha aberta | `IdentityMark` (só Opções) e o valor original. Outro valor salvo recusa. Conferir e gravar não se cruza com Remover |
| `MachineList.opened` | O login | `IdentityMark` da linha tocada, que quem chama guarda e devolve |
| `MachineList.refresh` | Consulta | `cache.revision` e cancelamento, sem suspender até publicar |
| `begin(for:scene:as:)` | A lista na tela | `IdentityMark` da linha. Sem ela, recusa |
| `DraftStore.inventory`, `removeAll` | A folha aberta e a vez no ator | Mesma época no cadastro e na folha. `removeAll` pergunta a época atual depois de ler a pasta e antes de cada registro |
| `DraftStore.requestDiscard`, `discardSaved` | Pergunta | Mesmo conjunto, ou a mesma referência e um cadastro novo |
| `DraftStore.store`, `discard`, `reconcile` | O editor aberto | Geração, revisão e referências. Gravam na época em que o texto foi escrito, nunca na nova |
| `beginSave`, `markPublishing`, `finishSave`, `finishPrevious` | A visita | Época e chave do visitante e referência da cópia. As notas 15 a 18 abaixo são da fatia Salvar |

As mutações de cada critério estão em `mutations.py`, com o número do critério no código.

### Homônimas, retirar e remover na tela

A decisão de cada tela fica em `ios/App/Machines`, sem SwiftUI, e os testes deste pacote a compilam por vínculo.
A view só desenha. As mutações usam o número do HM. As provas de interface só rodam no CI.

| HM | Decisão | Prova no Linux | Prova no simulador |
| --- | --- | --- | --- |
| HM1 a HM6, HM9 a HM11, HM13, HM14 | `MachineText`, `MachineNames` | `MachineTextTests`, `NamesTests` | `HomonymUITests` |
| HM12 | `HomonymQuestion`, `AddMachine`, `EditingText`. O endereço se compara só com `tailnetAddresses`, e só com linha que conecta | `HomonymQuestionTests`, `theSheetsThatEditSayWhatToDo` | `testAddingARepeatedShortNameAsksFirst`, `testAddingAnAddressOfTheListAsksFirst`, `testANameOfDigitsNeedsTheRest` |
| HM16 a HM18 | `MachineText.problem`, `MachineBrowser.Groups` | `MachineTextTests` | `testRowsThatDoNotConnectSayWhy` |
| HM28 a HM32 | `MachineRemoval`, `RemovalText` | `MachineRemovalTests` | `RemovalUITests` |
| 14.1 | `EditingText`, `SaveFeedback.change` | `aRemovedMachineTakesNoOptions`, `aChangeInAnotherWindowSaysWhereItWas` | `testOptionsOfAMachineThatLeftSaveNothing`, `testSeedRepairConflictKeepsDraftOrOpensCurrentList` |

A linha sem a marca manual (`MachineRemoval.row`): `.stays` se a lista obtida a traz, `.leaves` se não, `.notOffered`
se a consulta a informa sem oferecer conexão. Se ela sai com Opções editadas, a folha pergunta uma vez e Salvar ainda
vale. HM32 cita só os nomes da lista de Seeds diferentes do nome da Máquina.

`MachineRemoval` lê `Removal` e os rascunhos a cada mudança da lista e de novo depois do toque. Só apaga se o que a
folha disse ainda vale. Dos textos compara as marcas (`DraftInventory.marks`), que mudam a cada gravação, e não a quantidade.
O botão leva a revisão que estava na tela no toque, e `remove(_:)` não faz nada se ela já é outra: a pergunta nova fica.

**`stale` em Remover.** É recusa por mudança, nunca falha. A tela relê e volta à pergunta, só com o que ainda existe, com
nova espera e uma frase no topo:

| `Change` | Quando | O que a frase diz |
| --- | --- | --- |
| `.afterPart` | A remoção passou dos textos (`beginning`), ou os rascunhos falharam no meio | "Parte do que havia dela pode já ter sido apagada." |
| `.afterTexts`, com texto agora | Só os textos foram apagados, e o que há veio depois | "Os textos não salvos de antes já foram apagados, e há texto novo." |
| `.afterTexts`, sem texto agora | Só os textos foram apagados | "Os textos não salvos já foram apagados." |
| `.deciding` | Nada foi apagado | "Algo mudou enquanto você decidia. Confira de novo." |

Se a leitura nova traz a Máquina informada, vale HM31. Se ela virou Seed, HM32, com a mesma parte da frase no topo. `.unfinished` fica só para falha, e
Terminar remoção só apaga sem perguntar o que a folha já tinha mostrado (`Removal.isPart(of:)`). Fechada a folha, Opções relê
o que está guardado, se nada estiver sendo editado (`reread`). Com a Máquina já removida, mostra Opções vazias.

**Outra janela tirou a Máquina com a folha Remover aberta**. Depois de uma falha parcial, tirar só a
marca manual mantém Terminar remoção se restar identidade, Opções ou uma invalidação de cache
pendente. A folha descreve o que falta. Se Terminar remoção falhar de novo no mesmo ponto, a folha
diz “Ainda não foi possível.” e devolve o foco do VoiceOver a essa frase.

Quando a Máquina saiu e a folha já pode fechar (`.gone`, `afterGone(editing:)`), ela fecha antes de
qualquer pergunta. Ao fechar Opções, o foco vai para a linha seguinte ou, sem ela, para o título da lista.

| Edição em Opções | A outra janela | O que acontece |
| --- | --- | --- |
| Pendente | Removeu (`editOptions` devolve `removed`) | Alerta "{máquina} não está mais na lista", só com Fechar |
| Pendente | Só tirou da lista manual | "Descartar as alterações?". Continuar editando ainda pode salvar |
| Nenhuma | Qualquer das duas | Opções fecha, e o VoiceOver diz "{máquina} não está mais na lista" |

Nos tamanhos de acessibilidade, só o botão que não muda nada (`Action.isSafe`) fica fixo na folha. O outro vem depois do texto.

"Nada foi apagado." exige prova: nenhum rascunho nem gravação começou (`beginning`).
`DurableFile.Failure.published` diz que só falta confirmar a saída da lista, e repetir sincroniza o arquivo mesmo
sem o nome nele. Enquanto os rascunhos não puderem ser verificados, **Remover…** não aparece.
A contagem das sessões vem de `Sessions.shared.open(on:)`, também das que nenhuma janela mostra.

**Falta ligar**

- A verificação de envio (Editor sobre Access) e as telas de Rascunhos guardados e ilegíveis. Até lá, envio incerto
  ou rascunho ilegível da Máquina troca **Remover…** pelo texto de 14.2, e a folha não cita Ajustes.
- Sem tela: HM15 e HM26 (`savedDrafts`, `uncertainSaves`), HM19 a HM22 (`ReplacementPrompt`, `replaceIdentity`),
  HM23 a HM25 e HM27 (`BlockingSave`), e a parte de HM33 em Rascunhos guardados.

**Fonte de cada HM no pacote**

| HM | Fonte no pacote |
| --- | --- |
| HM1 a HM11 | `magicDNSName`, `MachineNames`, `rowID`. Ordem estável já vem da lista |
| HM12 | `MachineNames.named(_:)` antes de `addManual`, com o nome já normalizado por `ManualAddress` |
| HM13, HM14 | Nada além da lista. A linha já é uma só, ou nova |
| HM15, HM26, HM27, HM33 | `DraftStore.savedDrafts` ligado a `uncertainSaves` por `reference`. `chosenIn`, `blockedIn` e `roster.listed` também são fontes de HM26 e HM27. Escolha interrompida pode deixar uma cópia sem par: "Pode ter sido salvo", sem botão |
| HM16 a HM18 | `problem`, `nameless` |
| HM19 a HM22 | `ReplacementPrompt`, `replaceIdentity`, aviso `.replaced`. O aviso não diz se a época mudou nem se havia rascunhos: a faixa depende do `ReplacementPrompt` guardado pela janela que perguntou, e as outras mostram só título e Fechar. `hasDrafts` conta também registro sem texto ou ilegível |
| HM23 a HM25, HM27 | `BlockingSave` |
| HM28 a HM33 | `Removal`, `removeManualMark`, `remove`, `DraftStore.inventory`, `removeAll`, `RemovalRemainder`. Em `.unknown`, só Tirar da lista manual |

### Para a fatia Salvar

Notas 15 a 18 do parecer do PR, sem correção aqui:

- `DraftStore.finishPrevious`: a escolha feita em B se perde se a de A parou no meio, e a pessoa escolhe de novo em B.
- `chosenIn` ignora a época e pode incluir a própria Máquina. `blockedIn` ignora o destino e inclui Máquinas fora da lista.
- Um ID do nó aprendido depois da reserva não entra na tentativa.
- `finishSave`: uma escolha feita em outra Máquina invalida a resposta a caminho. Basta reler a tentativa e verificar de novo.

## Atalhos no ícone · P-027, P-028 e P-029

O ícone do app oferece até quatro atalhos, um para cada Máquina aberta por último, da mais recente
para a mais antiga. O título é o nome curto e o subtítulo é "Abrir sessão em {nome}". Quando duas
Máquinas da lista têm o mesmo nome curto, o subtítulo usa o nome completo. O atalho leva só o nome da
Máquina, que numa adicionada pelo IPv4 é o próprio endereço, como no Android. Não leva usuário de
acesso.

`MachineListState.lastOpened` traz as Máquinas guardadas em Recentes que estão na lista, até quatro,
e a lista mostra as três primeiras em `recent`. Tocar na linha e tocar no atalho gravam a Máquina em
Recentes. Os atalhos são refeitos quando a lista de uma janela muda, inclusive por remoção e por
redefinição. Enquanto as Máquinas adicionadas não podem ser lidas, o ícone fica como estava.

Só vale o atalho do próprio app, com nome não vazio de até 253 caracteres. O toque é entregue a uma
janela só e é executado uma vez: girar, reabrir ou recriar a janela não o repete. O nome é procurado
na lista local quando a janela está ativa:

| Situação | O que acontece |
|---|---|
| A Máquina está na lista | Abre ou retoma a Máquina, como o toque na linha |
| Saiu da lista | "{nome} não está mais na lista de máquinas." |
| Arquivos, Tela remota, ajustes, Adicionar, Opções ou um aviso aberto | "A sessão em {nome} abre quando você fechar esta tela." Nada é fechado |

Só o último nome fica pendente, e é conferido de novo quando a tela sai de fato. Uma folha que
pergunta sobre alterações continua aberta, e o pedido também.

O aviso aparece embaixo do que está por cima na janela que recebeu o atalho, dentro da folha quando
há uma, acima do teclado e das teclas extras, sem mover o conteúdo. Listas e formulários ganham
folga para rolar além dele. Fica até "Fechar" ou até a tela sair; "Fechar" tira só o aviso. Outro
atalho troca o nome no mesmo aviso. Ele espera sair um alerta, a página de Aprovação ou uma folha
do sistema, e um teclado que não deixe altura. O VoiceOver o anuncia uma vez, sem mover o foco.
A decisão está em `ios/App/Shortcuts/ShortcutDecision.swift`.

| Regra | Teste |
|---|---|
| Até quatro, na ordem dos recentes, só os listados | `theLastOpenedMachinesAreFourAndOnlyTheListedOnes`, `testUpToFourShortcutsInTheOrderOfTheRecents` |
| Nome curto, subtítulo e homônimas | `testMachinesThatShareAShortNameAreToldApart`, `testTheItemCarriesTheNameAndNothingElseOfTheMachine` |
| Lista vazia e lista ilegível | `testTheShortcutsFollowTheListAndWaitWhileItCannotBeRead` |
| Tipo e nome aceitos | `testOnlyTheShortcutOfTheAppWithAPlausibleNameCounts` |
| Uma vez, numa janela só | `testAShortcutIsCarriedOutOnce`, `testAShortcutGoesToTheOneWindowThatGotIt` |
| Espera, aviso e nova procura | `testAShortcutWaitsForTheList`, `testAMachineThatLeftIsSaidAndNothingOpens`, `testACoveredWindowKeepsOneNameAndLooksItUpAgain` |
| Na tela de início, app fechado e aberto | `testAShortcutStartsTheAppOnTheMachine`, `testAShortcutTakesTheRunningAppToTheMachine`, `testAShortcutWaitsForSettingsToClose`, `testTheNoticeStaysAboveTheKeyboardOfAdding` |

Ficam para o aparelho a leitura pelo VoiceOver, o atalho com duas janelas do iPad e o aviso sobre
Arquivos.
