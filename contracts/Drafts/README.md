# Rascunhos do Editor

Fatia de alto risco. Este mapa cobre armazenamento local no Linux, sem declarar paridade de nenhum ID. O único conteúdo de arquivo persistido pelo pacote é o previsto no [ADR 0003](../../docs/adr/0003-keep-unsaved-editor-drafts-on-the-phone.md). Os testes usam dados sintéticos e chaves de teste.

## Fronteiras

- O Editor recebe do FileBrowser a Máquina, a versão base (tamanho, segundos opcionais, SHA-256 dos bytes) e o formato. FileListing fornece os bytes do caminho absoluto original. A resolução do destino para RemoteSave fornece outros bytes, sem ida e volta por uma String. A revisão acompanha o texto, inclusive quando ele volta a ser igual ao original.
- Um único `DraftStore` por instalação serializa as operações. A entrada pública `DraftStore.open(directory:installation:generations:)` recebe o diretório exclusivo, o UUID próprio de Drafts e uma leitura síncrona das gerações em ordem, com um par por número reservado. `nil` em uma posição significa perda confirmada daquela chave. Em erro transitório, lançar sem criar chaves. A última geração deve estar completa. `KeyRing`, `KeyState` e o inicializador do ator continuam internos.
- O ator roda numa fila serial própria (`DiskQueue`, de Machines), fora das threads que as tarefas do Swift dividem. Um disco ou Keychain lento segura só as cópias, e a digitação e as outras telas seguem. O adaptador de disco continua síncrono. `open` não toca a pasta: ela é preparada no primeiro turno do ator, uma falha ali dá `.storage`, e o turno seguinte tenta de novo. Provas: `aSlowDiskLeavesTheRestOfTheAppRunning` e `openingLeavesTheFolderToTheFirstTurn`.
- `DraftScope(attempt)` recebe a Máquina e o UUID da época da mesma tentativa emitida por Machines. O UUID de instalação dos textos independe dessa época e da confiança. Nunca usar `hashValue`, o nome nem um UUID gerado por visita. A redefinição comum conserva a época. Remover e adicionar a Máquina ou redefinir também o cadastro cria outra, sem apagar nem religar as cópias antigas. O adaptador do app enumera a pasta de forma síncrona, sem chamar o ator nem buscar uma chave. Só um arquivo `.draft` é vestígio, inclusive sem bytes legíveis. Erro de enumeração impede concluir ausência.
- `DeviceStorage` reserva cada número no registro protegido antes de criar o par local no Keychain. O número reservado não volta a ficar livre se uma das operações falhar. Se o UUID estiver ausente com qualquer rascunho, a abertura falha. A consulta de chaves de outras gerações e a proteção das chaves seguem o [contrato de Machines](../Machines/README.md). O teste de composição `deviceDraftCompositionReopensWithoutCache` cobre o Linux. `encryptedTrustContract` e `publishedVectors` integram o alvo de teste do app.
- A tela mantém o editor único, o texto em memória, a gravação a cada segundo e ao sair, a comparação após leitura remota e os avisos S5, H7 e H10. `load` retorna rascunho opcional e geração ou lança um caso de `DraftError`. Só emite geração após leitura ou ausência comprovada. `store` aceita uma edição estritamente posterior. `discard` exige a origem e a revisão atuais da cópia, sem pendência, e invalida a abertura. `DraftOpen.origin` é o registro lido ou, sem rascunho, o que a primeira gravação vai criar. Reabrir depois de exclusão. O Kotlin em `FileBrowserDrafts.inOrder` absorve erro local e pode tratar a cópia como ausente. R12 exige erro explícito e quarentena no iOS.
- `pending(scope, destination:)` unifica os dois inventários da seção 5.3. O escopo inclui a época. Sem destino, retorna também tentativas de arquivos fechados da Máquina. Com destino, consulta caminho e destino resolvido em todas as gerações. Arquivos apresenta `unattributed` uma vez por visita e Ajustes usa `unreadableCopies`. O índice não revela o nome de uma Máquina quando falta a chave de conteúdo. A composição pode identificar as cópias atribuídas por UUID ao consultar os escopos conhecidos.
- A remoção interna `removeAll` invalida as aberturas desse cadastro e apaga apenas vínculos autenticados no escopo. Não está disponível à UI. Antes de expor a operação a Removal, Machines precisará reservar a Máquina e emitir `RemovalToken` de uso único, ligado ao processo, Máquina, época e conjunto exato revalidado de `PendingStamp` (registro, revisão, estado e tentativa). Sem origem comprovada não há marca nem remoção. Reserva, confirmação, cancelamento e repetição após erro parcial ficam com Removal. Não há token provisório.

## Gravação, índice e recuperação

Cada revisão vai para um temporário exclusivo com nome UUID no mesmo diretório. A sincronização do arquivo precede a troca por `rename` ou o primeiro vínculo exclusivo. No iOS o arquivo exige `F_FULLFSYNC`. A substituição e cada remoção terminam com `fsync` do diretório. A falha dessa barreira retorna erro mesmo se o novo registro já estiver visível. Reler antes de repetir. Um formato posterior retorna `.newerFormat`, fora do consentimento para apagar dano ou perda. O diretório ignora estágios incompletos e limpa resíduos da gravação interrompida ao iniciar. Um erro de enumeração ou leitura de arquivo interrompe o inventário inteiro. Um registro lido, mas sem chave ou com autenticação inválida, permanece byte a byte onde estava. O teste de morte interrompe processos Linux de fato. Falha de energia e garantias físicas do dispositivo não foram ensaiadas.

O cabeçalho contém versão, UUID do arquivo, gerações de chave, revisão e identificadores HMAC-SHA-256 da Máquina com época, do caminho e do destino reservado. Domínios distintos e campos com tamanho UInt64 big-endian separam os vínculos. A assinatura cobre o cabeçalho bruto e a instalação. O UUID precisa coincidir com o nome. As duas partes AES-256-GCM usam nonces aleatórios independentes de 96 bits e tags de 128 bits. A primeira protege a identidade necessária para consultar arquivos fechados. A segunda protege a edição e a tentativa com o cabeçalho assinado e os campos de instalação, Máquina, época e caminho nos dados associados. Ao abrir, o índice inteiro é recalculado. O provedor nunca recebe pedido para substituir ou apagar chaves.

A origem sem autenticação só avisa. Uma nova gravação usa outro UUID e, se preciso, uma geração independente fornecida pelo adaptador. Se o vínculo voltar, uma abertura baseada em ausência fica obsoleta. Havendo duas cópias, `copies` permite examinar as revisões e pendências e `load` exige conciliação. A escolha de texto cabe ao Editor. A quarentena atribuída impede gravar o próprio arquivo ou publicar por alias. A perda do índice pode ocultar uma publicação antiga até a recuperação da chave, risco aceito no contrato.

`beginSave` grava UUID, destino, chave pública da Máquina, versão base, hash e revisão enviados junto da edição. O caminho temporário é derivado do UUID e da pasta do destino. RemoteSave deve usar exatamente esse caminho e fornecer o hash dos bytes já formatados. A admissão é repetida em `markPublishing`, antes de qualquer exec. Até a marca, `finishNotSent` combina prova local e conclusão em uma única passagem pelo ator, sem rede e sem prova reutilizável. Depois dela, a publicação fica incerta até `finishSave` conferir a referência completa e o resultado definitivo. A integração interna com RemoteSave terá de fornecer a prova do resultado ou da verificação autenticada. O pacote não implementa SSH, resolução de conflito, abandono ou limpeza remota. Sucesso sem nova edição remove a cópia quando ela é a única. Se houver várias, a conclusão preserva todas para a escolha. Com edição posterior da mesma origem conserva o texto e atualiza a base. Recusa definitiva conserva a edição.

## Escolha entre cópias legíveis · P-127, H7 e H10

Se `load` devolver `.reconciliationRequired`, o Editor lê `copies(scope, path:)` e conserva cada `Draft.reference`. A referência opaca reúne o UUID do registro e a impressão SHA-256 de todos os bytes autenticados mostrados. Duas revisões iguais podem ter bases, texto ou fase diferentes.

A pessoa escolhe no Editor. Ao abrir, a folha mostra cada cópia sem pré-seleção, com o primeiro trecho diferente, número de linhas, data da base quando conhecida, texto integral, opção de copiar e indicação de envio não confirmado. Durante a edição, uma faixa preserva o foco e avisa que a continuação ainda está em memória. Esta também é uma opção e deve ficar vinculada à cópia em que a pessoa editava. A revisão não indica qual é mais recente. Decidir depois preserva tudo, mostra o arquivo da Máquina só para leitura e mantém Salvar indisponível com o motivo. O alerta confirma a exclusão irreversível com “Usar esta e apagar a outra” ou permite cancelar. A seção 15 do design dispensa a pergunta para textos iguais sem pendência. O pacote nunca deduplica textos automaticamente.

Depois da confirmação, passar todas as referências vistas, incluindo a escolhida, sem substituir a lista por uma nova consulta. `continuation` é só o texto que continuou a ser editado sobre a referência escolhida. Omitir para usar o texto dela.

```swift
let opening = try await drafts.reconcile(
    scope, path: path, seen: copies.map(\.reference),
    keeping: selected.reference, continuation: textInMemory
)
```

O ator revalida o conjunto inteiro antes de escrever. Referência trocada, nova, ausente ou repetida dá `.stale`. Mostrar que nada foi apagado e pedir nova escolha com a lista atual. Uma cópia ilegível atribuída ao arquivo mantém seu motivo de quarentena. Arquivos diferentes e cópias sem origem ficam intactos.

A operação grava no próprio registro escolhido, preservando a base e o formato dele. A nova revisão supera todas as vistas. Se não há sucessora representável, retorna `.invalid`. Primeiro ocorre a substituição atômica da escolhida. Só depois são removidas as outras, sob a mesma exclusão. Falha antes da substituição preserva todos os bytes. Falha de remoção ou morte do processo pode deixar a escolhida e outras cópias legíveis. Reler e repetir a decisão sobre as remanescentes. Se só restar uma, `load` já funciona. Em sucesso usar a nova abertura e atualizar o inventário. A geração antiga não vale para o próximo autosave.

| Situação na escolha | Resultado local |
|---|---|
| Reserva sem marca, em qualquer cópia | A mesma prova local de `finishNotSent` valida a reserva exata. A escolha consome a reserva sem enviar nada e impede uma marca tardia. Se sobrar uma cópia após falha, repetir com os dados atuais. |
| Uma publicação incerta na escolhida ou em outra | Manter ou transferir a tentativa completa, incluindo o UUID do temporário, destino, chave, base, hash e revisão enviados. Renovar a referência mesmo no mesmo registro. A faixa e o bloqueio por destino e alias continuam. Consultar `pending` novamente antes de verificar. Sucesso mantém o texto escolhido e só atualiza a base de uma continuação da própria tentativa. Recusa definitiva mantém texto e base. |
| Mesma tentativa em mais de um registro após interrupção | O inventário conta uma publicação e usa o vínculo mais novo. Na conclusão, limpar a pendência das cópias anteriores primeiro e da referência vigente por último. Os textos continuam disponíveis para escolher. |
| Duas publicações distintas | Retornar `.pending` sem gravar. Verificar uma delas antes de escolher. Mesmo com várias cópias, `finishSave` e `finishNotSent` exigem registro e tentativa exatos. Uma conclusão não altera a abertura ligada à outra cópia. Reler e escolher com as referências novas. |

| Critério | Teste Linux |
|---|---|
| D1 · escolher 1 ou 5 e retomar após reinício | `chooseAndResume` |
| D2 · ordem, revisão, falha e morte do processo | `chooseAndResume`, `choiceFailuresAreRetryable`, `interruptedChoice` com SIGKILL |
| D3 · mesmas referências e mesmos bytes | `staleChoices` |
| D4 · tentativa íntegra, vínculo renovado, alias e duplicata | `publishingFollowsChoice`, `choiceFailuresAreRetryable`, `interruptedChoice` |
| D5 · reservas e publicações distintas | `reservationsDoNotBecomePublications`, `resolveExactAttemptBeforeChoice` |
| D6 · conclusão pelo registro exato | `resolveExactAttemptBeforeChoice` |
| D7 · continuação e autosave obsoleto | `threeCopiesAndContinuation` |
| D8 · três cópias | `threeCopiesAndContinuation` |
| D9 · quarentena e isolamento | `quarantineDuringChoice` |
| D10 · negativos e fronteira pública | `mutations.py --choice`, `check-client.sh` |

## Rascunhos guardados e envio de outra época

O Editor recebe `DraftScope(attempt)` de uma abertura do cadastro atual. A lista em Ajustes usa `savedDrafts(current:)` com o mapa completo de Máquinas e épocas válidas. A composição fornece `nil` se não souber quais são válidas. Isso dá `.unavailableNow`. Um mapa vazio é uma leitura bem-sucedida de um cadastro vazio. Uma falha de inventário dá `.storage`. Os ilegíveis, inclusive os de origem desconhecida, continuam em `unreadableCopies()`.

Cada `SavedDraft` contém a referência opaca exata, Máquina, caminho em bytes, texto integral para copiar, fase, destino e temporário. A lista guarda cópias distintas sem compará-las por revisão. Não há abertura para editar ou religar. `.reserved` ainda não saiu do aparelho. Só `.uncertain` mostra “Pode ter sido salvo”. A tela não oferece descarte enquanto a edição estiver aberta. `discardSaved(_:current:confirm:)` relê os bytes e consulta as épocas antes e depois do alerta. Uma alteração invalida a escolha. A composição precisa fornecer uma leitura atual a cada consulta, sem converter uma falha em mapa vazio.

Ao confirmar o descarte de uma publicação incerta, o corpo cifrado perde o campo de edição e ganha `erasedRevision`. Apenas uma tentativa marcada admite esse estado. `text == nil` significa “Texto apagado”, enquanto `text == ""` ainda permite copiar ou descartar. A linha sem texto preserva os detalhes da tentativa e não oferece novo descarte. Uma falha mantém a incerteza recuperável. O descarte de uma reserva sem marca ou de um texto sem tentativa remove o registro.

`hasPreviousPublication(_:path:destination:)` cruza os dois caminhos em bytes da nova abertura com os dois da tentativa anterior, sob o mesmo nome de Máquina e uma época diferente. A reserva e a marca repetem a consulta independentemente. O bloqueio persiste sem texto, mas não impede edição local nem atinge outra Máquina ou arquivo. Sem conteúdo legível da outra época não há como atribuir o caminho. É o limite aceito no item 7. A consulta não substitui a checagem por Salvar de que a própria visita ainda pode iniciar um envio.

A integração de Salvar fornecerá `PreviousVerification` de uma visita autenticada atual, vinculada à referência e à tentativa exatas, e `RecordedChoice` da mesma verificação. A primeira exige Verificar ou Abandonar após verificação inconclusiva. A segunda só pode nascer depois de a escolha da pessoa estar gravada. A operação interna `finishPrevious` recusa divergência, preserva a edição e sua base se ainda houver texto e remove a linha se ele já tiver sido apagado. Repetir depois de uma falha exige reler o inventário. Nenhum desses tipos de prova é público. A tela, autenticação, limpeza do temporário, releitura e decisão de conflito pertencem a outras fatias.

## Rodada 2 · integração e testes

- **Editor**. Com uma ou mais cópias, confirmar a referência exata em `keeping:continuation:` para continuar um registro, ou fornecer uma edição independente completa em `using:`. A gravação independente precede as remoções. Se falhar uma remoção, reler as referências e repetir com `keeping:` sobre a cópia já gravada. Repetir diretamente com `using:` sempre cria outro registro. `DraftOrigin` identifica a linhagem local entre revisões e não serve como autorização de escolha. A ordem de apresentação depende do UUID, sem relação com a idade das cópias.
- **Salvar**. A conclusão de uma publicação fixa a base para gravações atrasadas daquela abertura. Uma releitura que adote outra versão exige nova geração por `load`. A escolha renova a referência e preserva a base independente quando `continuesPublication` é falso. Na conclusão, uma sombra legível da própria tentativa recebe a base publicada. Com chave ausente só se registra o comprovante de conclusão. Comprovante adulterado vai para a quarentena e não retira a tentativa.
- **Ajustes**. `SavedDraft.differsFromSent` compara os bytes formatados da cópia com o hash enviado. Se verdadeiro, avisar que o texto guardado difere do envio antes de consentir com o descarte. O valor ausente significa que não há texto ou tentativa para comparar. Um corpo ilegível sem atribuição entre os remanescentes conta em `unattributed`, mesmo com cabeçalho autenticado.
- **Salvar**. A tentativa carrega a base, o hash e a revisão enviados. Ao confirmar, só um texto que continua aquela tentativa adota a versão publicada. Uma escolha de outra origem, inclusive uma edição independente em memória, mantém a base em que começou. Isso prevalece sobre a regra antiga de sempre atualizar a base. O próximo Salvar compara essa base com a Máquina, conforme o ADR 0003. Uma edição enfileirada na mesma abertura conserva a base já confirmada. Uma reserva com base anterior é recusada. Depois de confirmar, o Editor deve adotar a versão correta.
- **Remover**. `removeAll` devolve `RemovalRemainder` com as contagens sem atribuição e da mesma Máquina em outras épocas. Só remove os vínculos comprovados do cadastro indicado. A composição ainda precisa obter a autorização de Remover e mostrar o que continua neste aparelho.
- **Proteção em revisão anterior**. Manter a fábrica de chaves de dispositivo daquele PR e uma única implementação de `DraftScope(attempt)`. Nesta base o vínculo deriva diretamente de `attempt.epoch.persistentID`. Ao juntar os PRs, manter a emissão de épocas de teste em cadastro temporário por laboratório e adaptar o inicializador de Machines. Manter também a distinção de falha temporária do provedor de chaves. A fábrica de dispositivo não faz parte deste PR.

Na escolha, a tentativa cifrada prepara comprovantes das cópias anteriores com o índice de cada uma. Se uma exclusão falhou e a chave da cópia ficou indisponível, a conclusão grava o comprovante antes de retirar a tentativa vigente. Ele contém somente UUIDs aleatórios de registros, impressão dos bytes cifrados e HMAC vinculado à instalação. Não reescreve a quarentena. Quando a chave retorna, a validação retira a tentativa somente da cópia exata e muda a referência exibida. O comprovante permanece independente da edição escolhida e fica sem efeito após a cópia alvo mudar ou sair.

| Item | Prova local |
|---|---|
| A1 e A2 · ADR 0003 | `unrelatedPublicationPreservesConflict`, `publishingFollowsChoice`, `queuedAutosaveKeepsPublishedBase` |
| A3 · ordem e interrupção | `durableOrderAndFailures`, `interruptedReplacement`, `abruptDeath`, `interruptedChoice` |
| A4 e A5 · formato e remoção | `futureFormatIsNotDamage`, `selectiveRemoval`, `keptDraftsAreNeverReattached` |
| A6 · chave recuperada após conclusão | `recoveredShadowStaysFinished` |
| B1 e D1 · cadastro exclusivo por teste | `registrationDefinesScope`, `roundTripAndIsolation` |
| B2 · H11 e T28 | `previousEpochBlocksBothTransitions`, `erasedTextKeepsUncertainty` |
| B3 e B4 · G22, G23 e H11 | `keptDraftsAreNeverReattached`, `revalidateDuringSavedDiscard`, `erasedTextKeepsUncertainty` |
| C1 a C5 · escolha da memória | `staleChoices`, `independentChoice`, `independentChoiceRechecksCopies`, `interruptedChoice`, `check-client.sh` |
| D2 · quatro regressões e reserva junto de publicação | `unrelatedPublicationPreservesConflict`, `publicationProofBeforeClearingShadows`, `markCannotUseAnotherOpening`, `combineReservationAndPublication` |
| D3 · abertura sem texto, sincronização, estágio e 0700 | `selectiveRemoval`, `privateDirectoryAndAbandonedStage`, `existingDirectoryIsPrivate` |

## Mapa do contrato

| IDs e desenho | Linux | Integração pendente |
|---|---|---|
| P-126 · S5 · T21 | `roundTripAndIsolation`, `staleWritersAndDiscard`, `interruptedReplacement`, `abruptDeath` | No Mac, relógio de 999/1.000 ms e saída imediata, editor único e janelas. Em iPhone e iPad, matar e reabrir com aviso, testar inatividade e miniatura. |
| P-126 · S5 · T22 | `publishedVectors`, `encryptedFramesHaveFreshNonces`, `bindingAndTamper`, `refusesSharedKeys`, `privateDiagnosticsAndInventoryErrors` | Compilar e repetir vetores no Mac com CryptoKit. Nos aparelhos, Application Support privado, proteção completa e exclusão de backup a cada troca, Keychain WhenUnlockedThisDeviceOnly sem sincronização, bloqueio, com e sem código, remoção do código, reinstalação e restauração em outro aparelho. Sem código, quem pode abrir o app pode ler o texto. |
| P-127 · S5 e H10 · T35/T39 | `temporaryLossAndExactConsent`, `unknownDoesNotBlockOrOverwrite`, `recoveredIndexRequiresReopen`, `attributedDamageAndMixedInventory`, `discardedQuarantineCannotReturnFromDelayedWrite`, `changedWhileAsking`, `failedDiscardConsumesConsentWithoutLeaking`, `mixedLossPreservesTemporaryCopies` | No Mac e nos aparelhos, preservar texto na tela, releitura e conflito, só oferecer descarte das perdas definitivas, confirmar e criar chave nova quando necessário. Validar restauração de UI e diagnósticos do app sem nome, caminho ou texto. |
| P-128 · H7 e H10 · T25/T36 | `noEmptySaveAfterWriteFailure`, `localConclusionAndLateMark`, `uncertainAcrossRotation`, `publicationRechecksDestination`, `proofAndNewerEdit`, `definitiveResults` | Mac e dispositivo com Arquivos e RemoteSave. Testar faixa com editor fechado, blocos, close, exec, reconciliação e Salvar e fechar. Os pontos de queda antes da marca têm o mesmo estado local. |
| P-128 · H7 e H10 · T23/T37 | `selectiveRemoval`, `resetDoesNotDependOnTrust` | Integrar redefinição, novo login, confirmação de remoção, consulta das épocas atuais e recuperação após falha parcial. |

## Kotlin

Os 18 casos de `core/src/test/kotlin/tech/intrador/tailterm/files/EditorDraftTest.kt` passam pelo Editor Android ou pelo codec. A coluna da direita separa o comportamento local da parte que depende de outro módulo.

| Teste Kotlin | Correspondente local ou motivo |
|---|---|
| `unsavedTextComesBackWhenTheFileIsOpenedAfterTheAppWasStopped` | `abruptDeath`, `roundTripAndIsolation`. Aviso em S5. |
| `aDraftIsOnlyForItsOwnFileAndMachine` | `roundTripAndIsolation`. |
| `savingARecoveredDraftWritesItAndForgetsIt` | `definitiveResults`. Escrita remota em RemoteSave. |
| `aSaveThatFailedKeepsTheDraft` | `definitiveResults`, `noEmptySaveAfterWriteFailure`. |
| `textTypedDuringASaveIsKeptOverTheVersionJustSaved` | `proofAndNewerEdit`. |
| `discardingOnTheWayOutForgetsTheDraft` | `staleWritersAndDiscard`. Escolha na tela. |
| `discardingARecoveredDraftShowsTheMachinesTextReadyToEdit` | `staleWritersAndDiscard`. Exibir a última leitura cabe ao Editor. |
| `aDraftOverAFileChangedSinceIsAConflictAndWritesNothing` | `roundTripAndIsolation` preserva base. Decisão de conflito em RemoteSave. |
| `aDraftTheMachineAlreadyHoldsIsNotOffered` | Editor compara após leitura, depois usa `discard` de `staleWritersAndDiscard`. |
| `typingBackToTheSavedTextForgetsTheDraft` | Editor detecta igualdade e aciona o mesmo descarte. |
| `aVisitEndedWithoutAChoiceKeepsWhatWasJustTyped` | A tela pede gravação imediata. `abruptDeath` cobre a última persistida. |
| `typingDoesNotWriteOnEveryKey` | O relógio de 1 s pertence à tela. |
| `theStoreIsNeverUsedOnTheThreadTheEditorTypesOn` | Ator independente do MainActor. Medir a integração na UI. |
| `aRecoveredDraftTypedBackToTheMachinesTextIsNoLongerADraft` | A igualdade e o aviso pertencem ao Editor. O descarte exige revisão vigente. |
| `typingNeverSettlesAConflictWithTheMachine` | Editor e RemoteSave conservam o conflito. `proofAndNewerEdit` impede concluir a tentativa por digitação. |
| `aStoreThatFailsNeverKeepsTheFileFromOpeningOrBeingSaved` | Divergência exigida por R12. `privateDiagnosticsAndInventoryErrors` e `attributedDamageAndMixedInventory` recusam ausência falsa e publicação insegura. |
| `removingAMachineForgetsItsDraftsAndNoOthers` | `selectiveRemoval`. |
| `aStoredDraftReadsBackAsItWasAndAnythingElseIsRefused` | `roundTripAndIsolation`, `bindingAndTamper`, `temporaryLossAndExactConsent`. |

Os demais testes que exercitam o armazenamento ou observam o texto na volta de uma operação estão listados a seguir. A entrada oculta `.draft.md` de `FileBrowserTest` é só um nome de arquivo.

| Arquivo Kotlin | Caso | Prova ou limite |
|---|---|---|
| RemovedMachineTest | `removingOneMachineLeavesThePromptAndTheDraftsOfAnother` | `selectiveRemoval`. A pergunta sobre chave pertence a Machines. |
| RemovedMachineTest | `aRemovalThatFailsLetsAPromptStillBeAnswered` | `failedDiscardConsumesConsentWithoutLeaking` propaga erro. Retomar a pergunta depende de Removal. |
| RemovedMachineTest | `aDraftOfAVisitStillOpenAtTheRemovalIsNotStored` | `selectiveRemoval` recusa a abertura antiga. |
| RemovedMachineTest | `aDraftBeingStoredAsTheRemovalStartsIsForgottenToo` | `selectiveRemoval` cobre gravação antes e depois do ponto serial da remoção. |
| MachineDirectoryStorageTest | `aRemovalCancelledWhileErasingDraftsStillForgetsTheMachine` | O trecho local de remoção não suspende. Cancelamento entre repositórios cabe a Removal. |
| MachineDirectoryStorageTest | `aRemovalCancelledWhileForgettingTheHostKeyStillForgetsTheMachine`, `aRemovalCancelledWhileTheNameIsErasedStillPublishesTheListWithoutIt` | A mesma asserção de exclusão local. Ordem com pins e cadastro cabe a Removal. |
| MachineDirectoryStorageTest | `aRemovalCancelledBeforeItsTurnChangesNothing`, `aCancelledRemovalThatAlsoFailsCanBeTriedAgain` | Reserva e repetição entre repositórios em Removal. |
| FileBrowserEditorTest | `leavingDirtyTextCanContinueEditingOrDiscardWithoutWriting`, `reloadingFromTheConflictWarningReplacesTheTextWithoutASecondStep` | O Editor decide se chama o descarte de `staleWritersAndDiscard`. |
| FileBrowserEditorTest | `saveAndCloseSavesThenLeaves`, `saveAndCloseWaitsForASaveInFlightAndSavesWhatWasTypedSince` | `definitiveResults` e `proofAndNewerEdit`. A tela aguarda e decide novo envio. |
| FileBrowserEditorTest | `aSaveAndCloseThatFailsStaysInTheEditorWithTheErrorAndTheText`, `aSaveAndCloseOverADroppedConnectionStaysInTheEditorWithTheText`, `aSaveAndCloseDroppedDuringItsWriteStaysInTheEditorWithTheText` | `definitiveResults`, `localConclusionAndLateMark`, `uncertainAcrossRotation`. Continuidade da visita no Editor. |
| FileBrowserEditorTest | `aSaveAndCloseThatConflictsShowsTheConflictWarningInTheEditor`, `cancellingAConflictKeepsTheDraftAndTheConflictAndWritesNothing`, `overwritingFromTheConflictWarningSavesOverTheChangedFile` | Alerta e confirmação em Editor e RemoteSave. A rejeição preserva o texto em `definitiveResults`. |
| FileBrowserEditorTest | `aMismatchOnReconnectReplacesTheDisconnectedSaveNotice`, `aMismatchOnReconnectReplacesTheDisconnectedReloadNotice`, `aChangedHostKeyStillWarnsAfterTheOwnerKeepsTyping` | Diferenciar troca de identidade e queda é responsabilidade da visita. A tentativa permanece em `proofAndNewerEdit`. |

## Verificação

Na raiz do repositório, com Swift 6.2.4 e o ambiente de bibliotecas preparado, execute os comandos abaixo.

```sh
timeout 120 swift test --package-path ios/Packages/Drafts -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
timeout 120 bash contracts/Drafts/check-client.sh
python3 contracts/Drafts/mutations.py
```

Usar `mutations.py --choice` para executar só os negativos da escolha. Cada execução de Swift tem limite de 120 segundos. O cliente compila a API comum e exige erros específicos para construção e uso indevidos. Para esta rodada, usar `mutations.py --round2`. Os argumentos `--lane 0` e `--lane 1` selecionam a cópia. As mutações usam duas cópias descartáveis, uma com as declarações do runtime sem os cabeçalhos de desenvolvimento do OpenSSL. Cada cópia começa e termina com a suíte verde. No meio, cada alteração isolada precisa falhar no teste indicado por uma asserção ou erro observado no teste. Erro de compilação não vale como detecção.

`publishedVectors` usa [NIST, AES-GCM de 256 bits, exemplo 5](https://csrc.nist.gov/CSRC/media/Projects/Cryptographic-Standards-and-Guidelines/documents/examples/AES_GCM.pdf#page=27) e [RFC 4231, caso 1](https://www.rfc-editor.org/rfc/rfc4231.html#section-4.2). No Linux, o adaptador usa libcrypto.so.3. No sistema Apple usa [CryptoKit](https://developer.apple.com/documentation/cryptokit/aes/gcm), ainda sem execução neste ambiente.

Os controles da integração com o Editor usam `python3 contracts/Drafts/mutations.py --editor` após `swift test --package-path ios/Packages/Drafts -j 2`. Executar sob o mesmo teto de recursos do [Editor](../Editor/README.md#reprodução-no-linux). Esses controles recompilam Drafts em duas pastas descartáveis e ligam os objetos de teste do SwiftPM. O [mapa da segunda rodada](../Editor/README.md#segunda-rodada-do-editor) identifica o teste de cada nota.
