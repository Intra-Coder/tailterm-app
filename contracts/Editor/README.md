# Editor de texto

Fatia Linux de alto risco. Não há tela neste pacote e nenhum ID recebe declaração de paridade. Os testes usam uma Máquina controlável, o ator de [Drafts](../Drafts) com armazenamento em memória e relógio manual. Os dados são sintéticos.

## Integração

1. A composição cria um `EditorVisit` por visita de Arquivos com a época do cadastro, o único `DraftStore` da instalação, um leitor e a ação de Salvar. Repassa a divergência da visita inclusive ociosa a `identityChanged()`. Uma divergência recebida na leitura ou no envio também bloqueia toda a visita. O adaptador autenticado interrompe o transporte e as operações. A troca de layout conserva o mesmo ator.
2. Em `open`, passar caminho original e destino resolvido absolutos em bytes, tamanho listado do arquivo ou do alvo, se conhecido, e ID da cena. O registro do processo reserva ambos os caminhos antes da primeira leitura. `focus` pede trazer a primeira cena à frente. `refused` mantém a pasta. Em `opened` o ator também pode expor uma falha de leitura. `retryRead` usa o caminho original. Cabe ao leitor restabelecer o enlace quando necessário, independentemente da listagem.
3. `TextReader.read` chama `begin` com o tamanho do arquivo aberto, `append` a cada bloco e devolve a `Version` dos bytes lidos, com tamanho real, segundos opcionais e SHA-256. Fechar o handle inclusive no erro. O adaptador é responsável pela origem dessa versão. O Editor verifica contagem e formato, decodifica uma única vez e não usa igualdade Unicode canônica para decidir se perdeu uma edição. Passar a `replace` intervalos UTF-16 em ordem decrescente. A prévia consome `state.text`, que também permite copiar sem o pacote acessar a área de transferência.
4. `inactive` força gravação. Antes de encerrar sem escolha, aguardar `endVisit` e conferir `closed`. Se a cópia falhou, o ator preserva o texto e a posse. A tela só pode afirmar que guardou o texto quando `durable` for verdadeiro. Interrupção abrupta pode perder o último intervalo, conforme [ADR 0003](../../docs/adr/0003-keep-unsaved-editor-drafts-on-the-phone.md). `requestClose` abre a escolha de saída. `dismiss` continua editando. A saída durante publicação preserva a tentativa, inclusive se o dono desistir da edição.
5. A implementação de `EditorSaver.save` pertence a Salvar. Ela recebe caminho, destino, geração e edição imutável. Usar `edit.base` mesmo depois de recuperar, e `edit.fileBytes` para tamanho, hash e conteúdo. Salvar revalida destino, versão e admissão, confirma qualquer sobrescrita com a pessoa e conclui a tentativa em Drafts antes de devolver a versão. Não há parâmetro de sobrescrita. A recusa `conflict` deixa escolher recarregar ou continuar editando. O próximo Salvar volta à pergunta sem reenviar. Somente com a pergunta aberta, `resolveConflict()` entrega a intenção `resolveConflict` a Salvar, com a revisão atual. Essa intenção pede a decisão e não autoriza a sobrescrita. A confirmação, a prova vinculada e a verificação de publicação ficam com Salvar.
6. Antes da marca de publicação, Salvar conclui localmente o não envio e pode devolver `dropped` sem travar o arquivo. Após a marca, devolve `unknown` e conserva a referência, mesmo quando também sinaliza divergência. O Editor consulta o inventário dos dois caminhos e oferece `inventory()` da Máquina a Arquivos com o editor fechado. A composição apresenta a faixa de origem desconhecida só uma vez por visita e mantém a lista em Ajustes. Em perda definitiva, Ajustes usa `requestDiscard` e `discardUnreadable` de Drafts com confirmação e inventário revalidado. A perda temporária não oferece descarte.
7. Chamar `retryDraft` após recuperar a chave, descartar ou verificar. O Editor drena a fila local, relê Drafts e guarda o texto antes de consultar a Máquina. O relógio, `inactive` e `endVisit` continuam trabalhando durante a leitura remota. O retorno de uma visita encerrada é ignorado. `readError` relata a leitura da Máquina e `draftError` relata a cópia local. A verificação pode mudar só a base de uma cópia já gravada. Quando a tentativa conhecida desaparece, o Editor também compara o hash enviado com a nova leitura. Um terceiro conteúdo mantém a base e abre conflito por tamanho ou SHA, sem usar os segundos como prova de mudança. A confirmação de abandono pertence a Salvar e fica fora dessa inferência.

### Inspeção e confirmação de cópias (item 7)

- Ler `state.copies` em qualquer ordem para comparar ou copiar o texto integral. `state.memory` expõe a edição em curso, inclusive base, formato e revisão. O rótulo de uma cópia não pode indicar qual é mais recente pela revisão. Durante o exame, a edição pode prosseguir sem garantia de gravação até começar a confirmação de uma cópia guardada. `deferChoice()` mostra a Máquina só para leitura e `resumeChoice()` volta à edição. Cancelar a confirmação não chama `choose`.
- **Só a confirmação** chama `choose(.stored(reference))` com a referência exibida ou `choose(.memory)`. Com uma ou mais cópias, `reconcile` confere o conjunto exato, devolve uma abertura nova e mantém a tentativa de publicação. Textos idênticos sem pendência dispensam pergunta. Duas tentativas de publicação distintas exigem verificação. `state.choice` distingue escolha necessária, adiamento, mudança do conjunto, falha e necessidade de verificar. Uma mudança exige examinar as referências novamente.
- Uma continuação usa `keeping:continuation:` apenas se o registro de origem, texto anterior, revisão e formato conferem. Se só a base mudou, vale a base que Drafts devolveu. Uma edição independente usa `using:` com o `Edit` integral, inclusive com uma só cópia guardada. A tentativa transferida continua bloqueando o envio, mas não empresta sua base ao texto escolhido. Após uma falha de exclusão, reler, mostrar as referências atuais e confirmar de novo. Se já existe a mesma edição independente gravada, repetir com `keeping:`.
- A escolha renova a referência da tentativa. Salvar deve consultar o inventário novo e usar a base da edição carregada. Uma referência antiga não comprova o resultado da edição escolhida. O Editor mantém a obrigação de comparar mesmo depois de trocar a referência.

### Ciclo da verificação de publicação

Há duas autoridades com vidas distintas. Drafts guarda a tentativa marcada, inclusive com o editor fechado. `verification` é a referência do Editor à tentativa do próprio caminho durante a conciliação. Um erro do último Salvar não representa essa referência. Enquanto ela existir, `state.needsDraftRetry` indica o bloqueio e a ação `retryDraft()`, mesmo sem `saveError`. Salvar, Salvar e fechar e o envio para resolver conflito ficam indisponíveis. A edição, a cópia e o diário local continuam disponíveis.

| Transição | Quem mantém ou encerra a referência | Efeito observável |
|---|---|---|
| Abrir ou reabrir | O novo ator começa sem referência local e consulta Drafts. Uma tentativa marcada ainda no inventário impede envio por `pending`. | A leitura da Máquina é obrigatória para editar. Verificar com Salvar e chamar `retryDraft()` depois da conclusão. |
| Salvar com resultado incerto | Salvar mantém a tentativa em Drafts. O Editor consulta o inventário e expõe `unknown`. | O bloqueio por pendência também vale nos outros caminhos para o destino. |
| Começar `retryDraft()` | Antes de atualizar o inventário, o Editor retém a tentativa marcada já conhecida do próprio caminho. Uma repetição sem nova tentativa preserva a anterior. | A releitura local pode renovar a geração e a base. Uma cópia ausente por si só não prova publicação. O sinal de conferência independe da referência, do inventário e do último erro. |
| Ainda pendente, geração indisponível ou leitura remota falhou | O Editor mantém o sinal de conferência e, enquanto não houver abandono, a referência da tentativa aplicável à edição atual. Digitar, perder atividade, escolher uma cópia ou receber um erro não conclui a verificação. | Consultar `pending`, `draftError`, `copies` e `readError`. Corrigir o impedimento e repetir `retryDraft()` depois de `refreshing` voltar a falso. |
| Geração válida, tentativa encerrada e leitura remota boa | O Editor encerra a referência após a comparação. A nova base vale, inclusive para edições posteriores, se a edição continuar a própria tentativa e uma destas condições ocorrer: Drafts registrou a publicação confirmada; ou a tentativa terminou em recusa e a leitura da Máquina tem exatamente os bytes enviados, pelo SHA-256, seja quem for que os gravou. A segunda não vale após abandono nem para edição de outra origem. Depois de reabrir, vale se a nova abertura ainda encontrou a tentativa pendente, e não vale se a tentativa já tinha sido consumida. A adoção não dispensa Salvar de revalidar destino e versão. | Texto divergente da base por tamanho ou hash exige conflito. O texto posterior fica no diário. Sem alteração, retirar a cópia. |
| Salvar confirmado | O sucesso substitui qualquer verificação anterior antes de atualizar a base e o diário. | Sem edição posterior, Salvo e nenhuma cópia. Com edição posterior, usar a versão recém-publicada. |
| Abandonar verificação | A confirmação pertence a Salvar. `retryDraft(abandoningVerification: true)` remove a referência, mantém o sinal e registra a intenção até a próxima comparação válida, inclusive se a rede cair. Não compara o hash enviado. | O inventário continua valendo. Abandonar não é autorização de sobrescrita. |
| Descartar o recuperado ou recarregar | O Editor sempre relê Drafts antes de remover e só remove a cópia desta edição, conforme [Posse da cópia](#posse-da-cópia). Sem cópia guardada, ou depois de remover a própria com sucesso, encerra a verificação e adota a leitura. | A edição seguinte parte da Máquina. Um hash anterior não autoriza salvar sobre outra versão. Se a cópia não puder ser lida ou removida, o texto e a cópia ficam e `reloadError` informa por que Recarregar foi recusado. Repetir `retryDraft()` reabre a pergunta se o conflito continuar. Uma cópia que a pessoa ainda não viu fica no disco e aparece em `copies`, com `reloadError == .reconciliationRequired`. Escolher uma cópia, ou descartar o recuperado com sucesso, limpa `reloadError`. |
| Sair e fechar | `endVisit` exige cópia durável se há edição ou entrada local em verificação. Um editor sem entrada local acompanha mudanças da Máquina e pode fechar mesmo após queda na conferência de outro caminho. Ao fechar, o ator libera o sinal e a referência e ignora respostas tardias. | Fechar não conclui a tentativa em Drafts. Se ainda estiver lá, reaparece ao reabrir. Se já foi consumida, a nova abertura compara a base da cópia recriada com a leitura antes de enviar. Quem confirma o descarte em `discardAndClose()` sempre sai, mesmo com o disco falhando ou divergência de identidade. Antes de apagar, o Editor relê o disco e remove só a cópia desta edição, inclusive a que chegou ao disco sem confirmação. Uma cópia que a pessoa ainda não viu fica para a próxima abertura. O registro e a tentativa que não puderam ser atualizados ou removidos ficam como estavam e reaparecem ao reabrir. `draftError` continua disponível depois de fechar para a tela avisar. |

Após a conciliação, se o texto em edição coincide com a leitura da Máquina e não há cópias em disputa nem pendências, a base passa a ser a versão lida. Isso vale ao abandonar a verificação e quando um terceiro deixou o mesmo texto. O próximo rascunho e o próximo Salvar usam a base, o tipo de quebra de linha e a presença ou ausência da quebra final dessa mesma leitura. Uma edição divergente conserva seu texto e seu formato. Quando o texto difere e a Máquina mudou em relação à base, o conflito continua impedindo o envio sem decisão.

Se há uma edição posterior no diário, a gravação de 1 s verifica a cópia em disco e grava no mesmo turno do ator de Drafts. Quando só a base da edição anterior mudou, a nova revisão e as teclas que chegarem durante a gravação herdam essa base. Assim, se `finishSave` ocorrer antes, a gravação conserva a base publicada. Se ocorrer depois, Drafts atualiza a nova revisão. Uma recusa mantém a base anterior. A conferência de geração continua a cargo de `store`.

Depois de uma publicação confirmada, a releitura local já adota a base, antes de comparar com a Máquina. A comparação com o hash enviado decide sozinha quando a tentativa terminou em recusa e a Máquina tem exatamente os bytes enviados. A edição posterior continua esses bytes e adota a versão lida, sem pergunta de conflito. Repetir a conferência após quedas não equivale a abandoná-la. `sentBytesOnMachineSettleRefusal` e `repeatedDropsKeepAttempt` cobrem os dois casos.

A recriação usa uma distinção de `DraftStore.finishSave`. A recusa deixa a edição no disco, a publicação consome o único registro da revisão enviada e o abandono é sinalizado separadamente. Para proteger a cópia recriada, o Editor usa o hash da tentativa marcada e a contagem dos bytes formatados da mesma revisão e base. Se a chave ocultou a tentativa ao receber `unknown`, o Editor calcula tamanho e hash a partir da edição imutável enviada nesta visita, desde que ainda corresponda à origem consumida. Não se usa o tamanho da edição posterior. Os segundos ficam desconhecidos até a leitura. A ausência no inventário não libera Salvar. Se a Máquina voltou ao conteúdo original, a divergência com a base de publicação exige conflito. Uma referência que não permite comprovar a revisão exige nova conferência.

Do início ao retorno da confirmação de uma cópia guardada, `confirmingStoredCopy` indica somente leitura. A composição bloqueia a entrada e `replace` recusa a tecla sem enfileirá-la. Confirmar a memória mantém a edição disponível. A falha libera a entrada e mantém o texto para nova escolha.

A faixa de 11.5 usa “Verificando o salvamento…” durante a conferência. Após erro, mostra “Ainda não foi possível confirmar”, a causa, “Verificar de novo” e “Continuar editando”. Sem tentativa em `pending`, repetir somente `retryDraft()`. Depois de digitar, mostrar “Último salvamento não confirmado · Verificar” com o motivo “Verifique o último salvamento antes”. Na conferência com o editor aberto, arquivo ausente, permissão negada, UTF-8 inválido e excesso de tamanho mantêm o bloqueio e a possibilidade de copiar o texto. Só afirmar que o texto está guardado se `durable` for verdadeiro.

### Posse da cópia

O Editor só apaga ou substitui uma cópia que esta edição gravou ou que a pessoa viu. `Possession` é a única autorização, e `persist` e `forget` não funcionam sem ela. Ela só nasce de três formas:

- **Reconhecida.** A releitura não encontrou cópia, ou encontrou o registro que esta edição escreveu, com o texto, o formato e a revisão que ela entregou a Drafts. Só a base pode mudar, porque a conclusão de Salvar a atualiza. `DraftOpen.origin` informa o registro antes da primeira gravação, então uma gravação que chegou ao disco sem confirmação também é reconhecida.
- **Mostrada.** O texto da cópia passou a ser o texto do editor no mesmo turno, por `show`.
- **Escolhida.** `reconcile` recebeu exatamente as referências exibidas e confirmadas.

Qualquer outra cópia encontrada numa releitura vai para `copies`, sem alterar o disco, e o Editor fica sem autorização até a escolha. Em Drafts, `discard` exige a origem e a revisão da cópia, além da abertura. Se a segunda de duas gravações seguidas falhar e a primeira tiver chegado sem confirmação, o conteúdo não coincide com a última entregue. O Editor então conserva a cópia e pergunta.

Se a exclusão falhar, o Editor relê o disco. `durable` só continua verdadeiro se a cópia ainda estiver lá. Se ela saiu e só a confirmação falhou, a próxima gravação ou a saída sem escolha guarda o texto de novo.

Se o envio terminou sem resposta, o texto desfeito conta como edição posterior e vai para o diário, mesmo que a leitura do inventário falhe nesse instante.

| Chamada | O que prova que a cópia é desta edição ou foi vista | Teste |
|---|---|---|
| Editor `persist` → `store` | `Possession`. A abertura ainda precisa apontar para o mesmo registro e a revisão precisa superar a guardada. | `typingKeepsUnseenCopy`, `staleOpening` |
| Editor `forget` → `discard` | `Possession` com origem e revisão. Drafts recusa outra origem, outra revisão ou tentativa pendente. | `reloadOffersUnseenCopy`, `leavingKeepsUnseenCopy`, `staleWritersAndDiscard` |
| Editor `start` → `forget` | O texto guardado é igual à leitura da Máquina que acabou de chegar e está na tela. | `equalAndUndo` |
| Editor `retryDraft` → `persist` → `forget` | O texto guardado é igual à leitura remota feita nesta conferência. Antes dela, ou se ela cair, a cópia fica. Se a leitura nova difere, o texto continua na tela como recuperado e a pergunta de conflito abre. | `oldReadingDoesNotEraseDraft` |
| Editor `saved` → `persist` → `forget` | Salvar acabou de confirmar que a Máquina tem o texto. | `noGhostAfterVerifiedSave` |
| Editor `replace`, relógio e saída → `persist` → `forget` | A pessoa voltou ao texto da Máquina, e a cópia guarda outro texto, que esta edição substituiu. Uma cópia igual ao texto na tela não sai por esse caminho. | `equalAndUndo`, `oldReadingDoesNotEraseDraft` |
| Editor `confirm` → `reconcile` | Referências exatas exibidas e confirmadas. | `deferAndRevalidate`, `choiceAfterReloadDecidesUnseenCopy` |
| Editor `loadDraft` → `reconcile` automático | Textos idênticos byte a byte e sem tentativa. Um exemplar fica, ainda sem posse. | `identicalCopies` |
| Editor `submit` → Salvar → `beginSave`, `markPublishing` | A geração de `Possession`. Salvar exige `copies` vazio e nenhum erro local. Regravam o mesmo texto com a tentativa. | `newBlockBeforeSave`, `staleOpening` |
| Drafts `finishSave` | Tentativa e prova da publicação. Só apaga a revisão enviada e publicada. Uma revisão posterior fica com a nova base. | `proofAndNewerEdit`, `noGhostAfterVerifiedSave` |
| Drafts `finishNotSent`, `finishPrevious`, `clearShadows` | Tentativa exata. Só tiram a tentativa ou mudam a base, e o texto fica. O registro só sai se já não tinha texto. | `previousChoiceCoversAllShadows`, `publishedShadowKeepsItsOwnBase` |
| Drafts `retireHiddenShadows` | Cria um comprovante novo e não altera cópia. | `tamperedReceiptIsIsolated` |
| Drafts `discardSaved` | Referência exibida, com impressão digital dos bytes, conferida de novo após a confirmação. | `registrationReturnsDuringDiscard` |
| Drafts `discardUnreadable` | Inventário ilegível exibido, igual antes e depois da confirmação. | `temporaryLossAndExactConsent`, `changedWhileAsking` |
| Drafts `removeAll` | Remoção da Máquina. É interna, sem chamada no Editor. A confirmação pertence a Máquinas. | `selectiveRemoval` |

`everyShortSequenceKeepsUnseenText` percorre todas as sequências de três passos com a chave e de quatro sem ela, e as de três com o rascunho oculto igual à leitura da abertura, entre digitar, mudar a Máquina, perder e recuperar a chave, recarregar, descartar e sair, falhar o disco e reabrir. `longSequencesKeepUnseenText` acrescenta sequências sorteadas com semente fixa, a partir de uma abertura sem a chave e de um conflito com o rascunho ainda oculto, exclusão recusada, gravação e exclusão sem confirmação, desfazer, prazo de 1 s, conferência, saída sem escolha e as duas escolhas. A cada passo, nenhum texto pode sumir do disco sem ter estado no editor nesta visita e sido substituído ou descartado pela pessoa, ou sem ter sido exibido e resolvido pela escolha, que conserva a cópia escolhida. A única outra saída é o texto ser igual ao que a Máquina tem naquele momento. No fim, tudo o que ficou precisa aparecer ao reabrir. Esses testes não enviam à Máquina. Os envios continuam em `shortPublicationSequences`.

### Segunda rodada do Editor

A tabela resume os pareceres finais sobre o Editor.

| Ponto | Situação | Teste |
|---|---|---|
| 86.1, recarregar durante conferência | Corrigido | `reloadCannotRaceVerification` |
| 86.2, 85.1 e 97.1, base da escolha com uma ou mais cópias | Corrigido | `independentChoiceWithOneCopy`, `independentOverSinglePublication`, `choosingUnrelatedCopyKeepsConflict`, `continueAfterBaseChanges` |
| 86.3, texto igual sem tentativa e atualização de segundos | Corrigido | `equalWithoutAttemptAdoptsFormat`, `notSentKeepsBase`, `sizeOrHashConflict` |
| 86.4, ordem do descarte, disputa e diário após resultado incerto | Proteções existentes, testes novos | `failedDiscardKeepsVerification`, `disputedMemoryKeepsFormat`, `unknownJournalFollowsRebasedParent` |
| 86.5, saída com falha ou escolha | Corrigido | `leaveAfterFailedCleanFlush`, `leaveDisputedMemory`, `disputedExitPreservesAttempt`, `confirmedDiscardLeavesWithFailingDisk`, `confirmedDiscardLeavesUnremovableCopy`, `confirmedDiscardLeavesAfterMismatch`, `leavingRefusesInput` |
| 86.6, arquivo ausente | Corrigido | `missingFileOffersCopyOnly` |
| 86.7, conflito com o próprio envio | Corrigido | `pendingOwnUploadOnlyOffersVerification`, `reloadEndsVerification` |
| 86.8, abandono após sucesso | Corrigido | `savedAbandonDoesNotCreateDraft` |
| 86.9, última linha vazia | Corrigido | `publishedTerminalLineIsClean` |
| 86.10, descarte após queda | Corrigido | `failedDiscardKeepsVerification` |
| 86.11, distinguir abandono após queda | Corrigido | `abandonSurvivesFailedRead`, `abandonmentDropsRetainedHash` |
| 86.12, faixa e saída | Contrato atualizado, tela futura | `reopenedRetryGate`, `journalDuringRead`, `mismatchOnSuccessfulResponse` |
| 97.2, remoção com cabeçalho válido e corpo ilegível | Corrigido | `oldUnreadableRemainder`, `selectiveRemoval` |
| 97.3, distinguir texto posterior pelos bytes enviados | Corrigido | `recoveryComparesSentBytes` |
| 97.4, origem após repetir, conclusão anterior, cadastro, autenticação e pasta | Proteções existentes, testes novos | `repeatedTransferKeepsOrigin`, `previousChoiceCoversAllShadows`, `registrationReturnsDuringDiscard`, `tamperedReceiptIsIsolated`, `rejectLinkedFolder` |
| 97.5, base da cópia anterior legível | Corrigido | `publishedShadowKeepsItsOwnBase` |
| 97.6, comprovante adulterado | Corrigido | `tamperedReceiptIsIsolated` |
| 97.7, base fixada pela abertura | Proteção existente, contrato atualizado | `queuedAutosaveKeepsPublishedBase`, `journalKeepsSettledBase` |
| 97.8, ordem na lista | Corrigido | `stableChoiceOrder` |
| 97.9, repetição após falha ao excluir | Corrigido no Editor | `retryMemoryAfterFailedUnlink` |
| Memória de origem independente após reinício | Corrigido | `unknownThenTwoCopies`, `restoreWhileEditing` |
| Verificar antes de recuperar a chave | Corrigido | `verificationBeforeKeyRetry`, `unknownJournalFollowsRebasedParent` |
| Prazo consumido durante a carga local de retryRead | Corrigido | `inactiveDuringRetryRead`, `typingDuringRetryRead` |
| Digitar durante escolha de cópia guardada | Já resolvido em R10 a R12 | `storedChoiceRejectsConcurrentInput`, `storedChoiceStaysReadOnlyThroughInventory`, `memoryChoiceKeepsConcurrentInput` |
| Interrupção entre etapas local e remota | Já resolvido com tentativa conhecida, ampliado para chave indisponível | `recreatedBaseAcrossRestart`, `verificationBeforeKeyRetry` |
| R1 a R18, formato e conflitos reais | Preservados conforme tabela de releitura | `shortPublicationSequences`, `reconciledFormat`, `divergentFormatStaysLocal` |
| Recarregar depois de falha do disco | Corrigido | `reloadWithoutStoredCopy`, `reloadRemovesUnconfirmedWrite`, `refusedReloadSaysWhy` |
| Desfazer durante envio sem resposta | Corrigido | `undoDuringUncertainSaveIsKept`, `undoSurvivesUnreadInventory`, `undoSurvivesFailedConclusion`, `reopenedUndoWaitsForComparison` |
| Desfazer sem a chave e digitar depois que ela volta | Corrigido | `undoWithoutKeyKeepsRevision` |
| Recusa e terceiro conteúdo do mesmo tamanho | Proteção existente, teste novo | `refusalWithSameLengthThirdParty` |
| Cópia nunca mostrada quando a chave volta | Corrigido | `reloadOffersUnseenCopy`, `typingKeepsUnseenCopy`, `leavingKeepsUnseenCopy`, `choiceAfterReloadDecidesUnseenCopy`, `everyShortSequenceKeepsUnseenText`, `longSequencesKeepUnseenText` |
| Motivo antigo em `reloadError` | Corrigido | `discardClearsReloadError`, `choiceClearsReloadError` |
| Rascunho igual a uma leitura antiga da Máquina | Corrigido | `oldReadingDoesNotEraseDraft`, `oldReadingAfterRefusedCleanup`, `everyShortSequenceKeepsUnseenText` |
| Exclusão que chegou ao disco sem confirmação | Corrigido | `unconfirmedDeletionIsNotDurable` |
| Descartar e sair após gravação sem confirmação | Corrigido | `leavingRemovesUnconfirmedWrite`, `leavingWithNothingStoredHasNoError` |
| Sair durante uma disputa não remove registro | Proteção existente, teste novo | `leavingDisputeKeepsEveryRecord` |


#### Estados para a tela e integração com Salvar

- Com tentativa marcada antes da primeira conferência, mostrar “Último salvamento não confirmado · Verificar”. Se `identityMismatch` for verdadeiro, omitir Verificar, permitir copiar e exigir nova visita. Salvar informa o resultado da tentativa verificada. Uma leitura boa, sozinha, não prova publicação. `needsDraftRetry` sem tentativa pede somente `retryDraft()`. Se a chave ocultou a referência, o Editor guarda a evidência do envio na visita. A confirmação de outra origem ou o abandono a invalida.
- Durante `refreshing`, mostrar “Verificando o salvamento…” quando a operação for uma conferência. Usar `endVisit()` para saída involuntária durante a leitura remota e não iniciar outra leitura. `abandonedVerification` indica que a pessoa já abandonou. Se a leitura cair, oferecer repetir a comparação sem perguntar de novo pelo abandono. Guardar a última causa apresentada mesmo que a digitação limpe o erro. Após descartar o recuperado com `readError`, avisar que o texto é da leitura anterior e repetir `retryDraft()`.
- `readError == .missing` na abertura oferece `copyOnly` para examinar e copiar, sem ativar edição ou envio. `retryRead()` volta a tentar a abertura. Com um editor já aberto, copiar de `text`. Uma falha de acesso ao rascunho continua em `draftError`.
- Se a memória em disputa não está durável, mostrar “O texto em edição ainda não pode ser guardado” e “Copie-o ou continue com uma das cópias guardadas. Se o app fechar, este texto se perde.” Ações “Copiar todo o texto”, “Escolher uma cópia” e “Continuar editando”. `canChooseMemory` informa se é possível confirmar o texto atual. Com duas publicações distintas, verificar antes de escolher. `prompt == .leave` pede confirmação para descartar o texto só em memória. `dismiss()` conserva a edição.
- Antes de ligar o app, a composição de Proteção deve entregar um único `DraftStore` por instalação no processo, inclusive em duas janelas concorrentes. Registro ilegível ou ausente com arquivos exige saída confirmada que preserve a pasta original, sem reutilizar gerações. São os itens 3 e 4 de Proteção 3. Este pacote recebe o ator por injeção e não cria o registro.

### Limite observado em revisão anterior

- Se o envio nunca foi publicado e a cópia ilegível foi descartada após perder a chave, a ausência do registro pode ser interpretada como publicação. A base provisória causa conflito falso contra o original, sem perda do texto. Distinguir essas causas de remoção fica fora desta rodada.

### Provas da releitura após reabertura

O teste de sequências percorre 116 caminhos. São 80 combinações de cinco desfechos (publicação, recusa, verificação, abandono e coincidência de texto), reabertura, edição posterior, queda na releitura e mudança de terceiro. Outros oito caminhos combinam descarte ou recarga, reinício e nova mudança. Quatro verificam o abandono sem digitação enquanto a Máquina muda, com e sem pendência por outro caminho e queda da primeira leitura. Os 24 restantes variam o instante da gravação de 1 s (antes da conclusão, antes da releitura, durante a leitura ou depois da queda), reinício e publicação com ou sem restauração por terceiro ou recusa. Conferem o texto enviado e a versão, o conflito diante de mudança, a base da primeira edição após conciliação limpa e a ausência de cópias após sucesso ou descarte. O reinício em Linux cria outro Editor, outra visita e outro ator de Drafts sobre os mesmos registros em memória. A interrupção real do processo continua para aparelho. M1 testa a tecla durante a confirmação da memória, que permanece editável. R10 cobre separadamente a recusa de entrada durante a confirmação da cópia guardada.

| Critério | Teste |
|---|---|
| R1 | `reopenedRetryGate`, `verificationNeedsGeneration` |
| R2 | `reopenedRetryGate`, `failedFlushWhileVerifying` |
| R3 | `noOldBaseAfterReopening`, `thirdRestoresEarlierPublication`, `rejectedPublicationKeepsOriginal` |
| R4 (1a) | `thirdRestoresEarlierPublication` |
| R5 | `thirdDuringVerification` |
| R6 (1b) | `noGhostAfterVerifiedSave` |
| R7 (1c) | `noOldBaseAfterReopening`, `recreatedBaseAcrossRestart`, `recreatedBaseUsesExactSentBytes` |
| R8 | `abandonSurvivesFailedRead`, `abandonDoesNotRecapturePendingHash` |
| R9 | `autosaveBeforeResponse` |
| R10 (nota 2) | `storedChoiceRejectsConcurrentInput`, `storedChoiceStaysReadOnlyThroughInventory` |
| R11 | `storedChoiceFailureUnlocksInput` |
| R12 | `memoryChoiceKeepsConcurrentInput` |
| R13, abandono com e sem reabertura e queda | `abandonedTextMatchesSent` |
| R13, terceiro com o mesmo texto sem abandono | `thirdMatchesCurrentText` |
| R13, próxima edição após reinício | `reopenAfterCleanReconciliation` |
| R13, mudança divergente | `differentTextStillConflicts` |
| R14, descarte e recarga | `discardEndsVerification`, `reloadEndsVerification` |
| R15, gravação entre conclusão e releitura | `journalKeepsSettledBase`, `autosaveBeforeVerificationRead`, `autosaveBeforeResponse` |
| R16, abandono sem entrada local | `cleanAbandonHasNoDraft` |
| R17, encerrar após salvar | `successClearsPriorVerification` |
| R17, aguardar inventário e abandonar referência retida | `abandonmentWaitsForInventory`, `abandonmentDropsRetainedHash` |
| R18, CRLF e ausência de quebra final após abandono ou coincidência com terceiro | `reconciledFormat` compara os bytes enviados após trocar a segunda linha |
| R18, divergência mantém texto, formato e conflito | `divergentFormatStaysLocal` |
| Sequências | `shortPublicationSequences` |
| M1 | `memoryChoiceKeepsConcurrentInput` |
| M2 | `verificationNeedsGeneration` |
| M3 | `plainSaveAfterFailedClose` |
| M4 | `mismatchOnSuccessfulResponse` |
| M5 | `failedFlushWhileVerifying` |

O caminho público impede Salvar enquanto houver verificação. Para provar a defesa de `saved` separadamente, `successClearsPriorVerification` injeta uma referência antiga no ator de teste depois da admissão, com a resposta de Salvar suspensa. Os outros dois testes de R17 exercitam a interface pública. Cada retirada precisa produzir falha de expectativa.

### Provas da correção em Linux

| Critério | Teste |
|---|---|
| E1 | `verifiedPublication` |
| E2 | `verifiedWithNewerEdit`, `verificationSurvivesReadFailure`, `sentBytesOnMachineSettleRefusal`, `repeatedDropsKeepAttempt`, `laterEditMatchesPreviousMachine` |
| E3 | `autosaveBeforeResponse` |
| E4 | `autosaveBeforeVerificationRead` |
| E5 | `verifiedAgainstThirdContent`, `newerInputAgainstThirdContent`, `sizeOrHashConflict` |
| E6 | `notSentKeepsBase` |
| E7 | `journalDuringRead` |
| E8 e nota 8 | `latestOnReadReturn`, `retryOwnCopy` |
| E9 | `recoveryAfterDiscard`, `lossAndRecovery` |
| E10 | `refreshWriteFailure` |
| E11 | `unknownThenTwoCopies`, `deferAndRevalidate` |
| E12 | `restoreWhileEditing`, `restoreStoredChoice`, `continueActualCopy`, `chooseWithPublication`, `twoPublicationsBlockChoice`, `identicalCopies`, `deferAndRevalidate`, `failedChoicePreservesMemory`, `unknownThenTwoCopies` |

A nota 6 tem teste próprio em `typingDuringRetryRead`. A leitura local fica retida enquanto uma tecla chega após a nova leitura da Máquina.

### Notas do parecer de revisão anterior fora da correção

Perguntas em aberto para Salvar, sem decisão neste contrato.

- 4. Quem coordena a reserva de N se o diário já gravou N+1 antes de `beginSave(N)`?
- 14. Quem conclui a tentativa sem marca de publicação como não enviada na reabertura e em que momento libera Salvar?

Outros pontos para acompanhamento.

- 5. Fechar por `requestClose` enquanto se repete uma leitura.
- 7. Intenção de Salvar e fechar após falha local posterior à publicação.
- 9. Geração consumida quando a divergência de identidade coincide com o sucesso remoto.
- 10. Pergunta de saída ainda aberta quando termina o envio.
- 11. Notificação de alterações assíncronas. A composição ainda precisa consultar o estado.
- 12. O parecer apontou lacunas nos testes de exclusão durante a conclusão, divergência após sucesso, limpeza da intenção de fechar e conflito após desbloqueio. A fila local agora ordena a conclusão. E9 exige que o desbloqueio isolado não cause conflito.
- 13. Arquivo ausente agora permite consulta da cópia local. Outros erros iniciais exigem nova leitura.
- 15. Integração da saída que preserva o texto com os rótulos da futura tela em caso de pendência ou divergência.
- 16. Distinção entre espera pela reserva e envio em curso.
- 17. Apresentação de cópias que reaparecem sem rede. A releitura local agora precede a consulta remota. A apresentação automática fica para a integração.

## Limites e diferenças

- O Kotlin absorve falhas locais. R12 exige aviso e proíbe tratar falha de leitura como ausência. Digitar o texto da Máquina limpa o estado, mas não atualiza silenciosamente a versão original do rascunho. A confirmação de descarte usa a última leitura. A edição exige leitura remota. Arquivo ausente admite consulta da cópia local.
- A composição obtém `DraftScope(attempt)` da mesma inscrição em Machines e o `DraftStore` de `DeviceStorage.drafts()`. Nenhuma tela liga os dois ainda. Só os testes usam acesso interno para preparar dados sintéticos e simular o resultado da publicação. Não se cria identidade alternativa no produto.
- Não se exercitou rede, SFTP, armazenamento físico, comandos de publicação, escolha de sobrescrita, autenticação ou tela. As provas sobre não envio, remoção seletiva e sobrevivência à rotação das chaves em disco estão em [Drafts](../Drafts). Os testes daqui observam a repercussão no Editor. T20, T22, T23, T25, T35, T36 e T39 ainda exigem as integrações descritas no mapa.

## Mapa de aceitação

| ID | Design | Comportamento em Linux | Mac e aparelho |
|---|---|---|---|
| P-110 | A4, A8 | `modesAndFocus` abre Markdown em prévia e mantém a edição ao alternar. `retrySameBytes` não oferece conteúdo no erro. | No Mac, integrar prévia e painel. No iPad, expandir, redimensionar e girar sem perder texto ou foco. |
| P-111 | A4 | `sizeAtEveryStep` usa tamanho da entrada ou do alvo, do arquivo aberto e dos blocos, com 1 MiB inclusive. | Testar arquivo e link por SFTP e o aviso com tamanho. |
| P-112 | F3 | `retrySameBytes`, `lineEndings` distinguem permissão e UTF-8 inválido. NUL em UTF-8 válido é texto. | Ler aviso pelo VoiceOver, fechar sem repetir. |
| P-113 | A8 | `retrySameBytes` conserva bytes não UTF-8 do caminho sem consultar a pasta. | Derrubar enlace e impedir a listagem durante a reconexão real. |
| P-114 | A4, A8, F3 | `conflictKeepsOriginalBase` recusa entrada durante recarga. | Fonte, teclado, IME, autocorreção, posição e visibilidade de Salvar exigem a tela. |
| P-115 | F3, H8 | `statusAndNewerText`, `leaveOptions`, `newBlockBeforeSave`, `conflictKeepsOriginalBase` distinguem os cinco estados e disponibilidade. | Ponto no título, comando de teclado e anúncio único de cada mudança. |
| P-116 | H2 | `lineEndings`, `pasteUsesOnlyInsertedRange` conferem os bytes, inclusive CR isolado antes e depois do trecho inserido. | Confirmar seleção e múltiplas substituições pelo teclado do sistema. |
| P-122 | H2, H5 | `statusAndNewerText`, `saveAndCloseWaits` preservam edições posteriores e a nova base. | Com Salvar, digitar durante envio e verificação, manter foco quando surgir a faixa. |
| P-123 | F3, H8 | `leaveOptions`, `saveAndCloseWaits`, `failedSaveAndClose` aguardam sucesso e conservam erros e conflitos. | Voltar por gesto, tecla e alertas, incluindo a espera da reserva em 11.4. |
| P-125 | H2, H8 | `visitMismatch`, `mismatchWhileSaving`, `failedSaveAndClose` mantêm o bloqueio e o texto para copiar. | Renegociação SSH real, impressões e Copiar todo o texto. |
| P-126 | A4, A8, S5 | `staleOpening`, `oneSecondAndExit`, `slowAndFailedDisk`, `modesAndFocus` cobrem T21 no limite do Editor. | Janelas reais, ciclo de vida, interrupção do processo, Keychain, bloqueio e backup descritos em Drafts. |
| P-127 | S5, H10 | `recoveryAndConsent`, `equalAndUndo`, `unknownThenTwoCopies`, `restoreWhileEditing`, `lossAndRecovery` cobrem recuperação, T35 e T39. | Matar o app e reabrir com aviso, testar falha temporária e definitiva e troca de geração no aparelho. |
| P-128 | H5, H7, H8, H10 | `pendingAcrossAliases`, `damagedDestinationOnly`, `privateDiagnostics`, `recoveryAndConsent` cobrem inventário, descarte e privacidade. | Faixa em Arquivos sem editor aberto, Ajustes, verificação por Salvar, logs, restauração e miniaturas sem sentinelas. |

## Kotlin

Referências em `core/src/test/kotlin/tech/intrador/tailterm/files`. Cada nome aparece na tabela de seu arquivo. Casos de publicação ficam com Salvar, conforme o [ADR 0002](../../docs/adr/0002-save-replaces-with-mv-on-the-same-connection.md).

### FileBrowserEditorTest

| Teste | Prova ou responsabilidade |
|---|---|
| `markdownOpensInPreviewAndPlainTextOpensInEdit` | `modesAndFocus` |
| `aboveLimitIsRefusedFromTheListingButExactlyOneMibOpens` | `sizeAtEveryStep` |
| `aListedLinkUsesItsListedTargetSizeForTheRefusal` | `sizeAtEveryStep` |
| `crlfPasteUsesTheFilesLineBreakWithoutChangingAnExistingCarriageReturn` | `pasteUsesOnlyInsertedRange` |
| `pastingBeforeALiteralCarriageReturnKeepsItInACrlfFile` | `pasteUsesOnlyInsertedRange` |
| `pastingBeforeALiteralCarriageReturnKeepsItInAnLfFile` | `pasteUsesOnlyInsertedRange` |
| `leavingDirtyTextCanContinueEditingOrDiscardWithoutWriting` | `leaveOptions` |
| `saveAndCloseSavesThenLeaves` | `failedSaveAndClose` |
| `saveAndCloseWaitsForASaveInFlightAndSavesWhatWasTypedSince` | `saveAndCloseWaits` |
| `aSaveAndCloseThatFailsStaysInTheEditorWithTheErrorAndTheText` | `failedSaveAndClose` |
| `aSaveAndCloseOverADroppedConnectionStaysInTheEditorWithTheText` | `failedSaveAndClose` |
| `aSaveAndCloseDroppedDuringItsWriteStaysInTheEditorWithTheText` | `failedSaveAndClose` |
| `aSaveAndCloseThatConflictsShowsTheConflictWarningInTheEditor` | `failedSaveAndClose` |
| `cancellingAConflictKeepsTheDraftAndTheConflictAndWritesNothing` | `conflictKeepsOriginalBase` |
| `reloadingFromTheConflictWarningReplacesTheTextWithoutASecondStep` | `conflictKeepsOriginalBase` |
| `overwritingFromTheConflictWarningSavesOverTheChangedFile` | `delegateConflictDecision` entrega a intenção. Salvar confirma e publica. |
| `theStatusReadsUnsavedThenSavingThenSaved` | `statusAndNewerText` |
| `aChangedHostKeyStillWarnsAfterTheOwnerKeepsTyping` | `visitMismatch` |
| `aMismatchOnReconnectReplacesTheDisconnectedSaveNotice` | `failedSaveAndClose` |
| `aMismatchOnReconnectReplacesTheDisconnectedReloadNotice` | `visitMismatch` |
| `retryReadOpensTheSameMissingFileAfterItReturns` | `retrySameBytes` |
| `retryReadReconnectsAndOpensTheSameFileEvenIfTheListingCannotReload` | `retrySameBytes` |
| `aFileThatGrewAfterListingIsRefusedByTheRead` | `sizeAtEveryStep` |
| `nonUtf8AndPermissionRefusalsCanCloseWithoutRetrying` | `retrySameBytes` |

### EditorDraftTest

| Teste | Prova ou responsabilidade |
|---|---|
| `unsavedTextComesBackWhenTheFileIsOpenedAfterTheAppWasStopped` | `recoveryAndConsent` |
| `aDraftIsOnlyForItsOwnFileAndMachine` | modesAndFocus e roundTripAndIsolation em Drafts. |
| `savingARecoveredDraftWritesItAndForgetsIt` | `statusAndNewerText` |
| `aSaveThatFailedKeepsTheDraft` | `failedSaveAndClose` |
| `textTypedDuringASaveIsKeptOverTheVersionJustSaved` | `statusAndNewerText` |
| `discardingOnTheWayOutForgetsTheDraft` | `leaveOptions` |
| `discardingARecoveredDraftShowsTheMachinesTextReadyToEdit` | `recoveryAndConsent` |
| `aDraftOverAFileChangedSinceIsAConflictAndWritesNothing` | `conflictKeepsOriginalBase` |
| `aDraftTheMachineAlreadyHoldsIsNotOffered` | `equalAndUndo` |
| `typingBackToTheSavedTextForgetsTheDraft` | `equalAndUndo` |
| `aVisitEndedWithoutAChoiceKeepsWhatWasJustTyped` | `oneSecondAndExit` |
| `typingDoesNotWriteOnEveryKey` | `oneSecondAndExit` |
| `theStoreIsNeverUsedOnTheThreadTheEditorTypesOn` | `slowAndFailedDisk` |
| `aRecoveredDraftTypedBackToTheMachinesTextIsNoLongerADraft` | `equalAndUndo` |
| `typingNeverSettlesAConflictWithTheMachine` | `conflictKeepsOriginalBase` |
| `aStoreThatFailsNeverKeepsTheFileFromOpeningOrBeingSaved` | slowAndFailedDisk e lossAndRecovery. R12 exige avisar e impedir publicação insegura. |
| `removingAMachineForgetsItsDraftsAndNoOthers` | Drafts e Remover. selectiveRemoval cobre a parte local. |
| `aStoredDraftReadsBackAsItWasAndAnythingElseIsRefused` | Drafts. roundTripAndIsolation e bindingAndTamper cobrem o codec. |

### TextEditingTest

| Teste | Prova ou responsabilidade |
|---|---|
| `readTextReturnsAUtf8FileWithItsVersion` | lineEndings e conflictKeepsOriginalBase. O leitor fornece a versão dos bytes. |
| `aFileThatIsNotUtf8IsNotText` | `retrySameBytes` |
| `aFileAboveOneMibIsTooLargeWithItsSize` | `sizeAtEveryStep` |
| `savingChecksTheEncodedSizeIncludingCrlfAndTheFinalNewline` | Salvar. Publicação na Máquina. |
| `savingKeepsTheOriginalGroupWhenNewFilesInheritADifferentGroup` | Salvar. Publicação na Máquina. |
| `aRefusedGroupChangeLeavesTheOriginalUntouched` | Salvar. Publicação na Máquina. |
| `savingReplacesTheFileWithMvOnTheSameConnectionAndKeepsItsPermissions` | Salvar. Publicação na Máquina. |
| `overlappingSavesStageTheirOwnText` | Salvar. Publicação na Máquina. |
| `twoOrdinarySavesFromTheSameVersionOnlyPublishOneEdit` | Salvar. Publicação na Máquina. |
| `aSaveLeavesAnExistingLockAndTheOriginalAlone` | Salvar. Publicação na Máquina. |
| `savingAFileWhoseContentChangedOnTheMachineIsAConflictAndLeavesItAlone` | Salvar. Publicação na Máquina. |
| `savingDetectsChangedBytesEvenWhenSizeAndModificationTimeAreUnchanged` | Salvar. Publicação na Máquina. |
| `savingAFileWhoseModificationTimeChangedOnTheMachineIsAConflict` | Salvar. Publicação na Máquina. |
| `savingAFileUnchangedOnTheMachineSinceItWasReadSucceeds` | Salvar. Publicação na Máquina. |
| `savingAnUnchangedFileWithAPreEpochModificationTimeSucceeds` | Salvar. Publicação na Máquina. |
| `overwritingAfterAConflictReplacesTheChangedFile` | Salvar. Publicação na Máquina. |
| `savingKeepsLfOrCrlfAndThePresenceOrAbsenceOfTheFinalNewline` | `lineEndings` |
| `theEditorSeesLfBreaksWithoutTheFinalOne` | `lineEndings` |
| `aCarriageReturnJustBeforeACrlfBreakSurvivesAReadAndSave` | `lineEndings` |
| `aFileMixingLineEndingsIsSavedWithItsFirstStyle` | `lineEndings` |
| `fileNamesReachTheShellLiterally` | Salvar. Publicação na Máquina. |
| `aSymbolicLinkIsSavedThroughToItsFile` | Salvar. Publicação na Máquina. |
| `aFileTheLoginUserCannotReadIsPermissionDenied` | `retrySameBytes` |
| `aSaveIntoAFolderTheLoginUserCannotWriteIsPermissionDeniedAndLeavesTheOriginal` | Salvar. Publicação na Máquina. |
| `aReadOnlyFileIsNotReplacedEvenInAWritableFolder` | Salvar. Publicação na Máquina. |
| `aConnectionDroppedWhileTheTemporaryFileIsWrittenLeavesTheOriginalWhole` | Salvar. Publicação na Máquina. |
| `aConnectionDroppedJustBeforeTheReplaceLeavesTheOriginalWhole` | Salvar. Publicação na Máquina. |
| `aReplaceTheMachineRefusesToRunWhileTheConnectionLastsIsAFailedSave` | Salvar. Publicação na Máquina. |
| `aLaterSaveDoesNotTouchATemporaryFileLeftByADroppedConnection` | Salvar. Publicação na Máquina. |
| `aFailureWhileTheConnectionLastsRemovesTheTemporaryFile` | Salvar. Publicação na Máquina. |

## Reprodução no Linux

Usar o Swift 6.2.4 da máquina e executar da raiz. A suíte também prepara os objetos de teste usados pelo segundo comando.

```sh
export TMPDIR="$(mktemp -d)"
mkdir -p "$TMPDIR"
timeout 120 swift test --package-path ios/Packages/Editor -j 2 -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
timeout 120 swiftc -j 2 -swift-version 6 -strict-concurrency=complete -warnings-as-errors -typecheck -parse-as-library -module-name Editor -I ios/Packages/Editor/.build/debug/Modules -Xcc "-fmodule-map-file=$PWD/ios/Packages/Drafts/Sources/CDraftCrypto/module.modulemap" -Xcc "-fmodule-map-file=$PWD/ios/Packages/Machines/Sources/COpenSSL/module.modulemap" ios/Packages/Editor/Sources/Editor/*.swift
python3 contracts/Editor/mutations.py --round2
```

O controle limita cada compilação, ligação e execução de testes a 120 segundos e usa duas pastas temporárias, uma por execução paralela. Recompila todo o módulo Editor em cada caso e liga os objetos inalterados de testes e dependências do SwiftPM. Cada execução começa e termina com a suíte verde. No meio, só conta uma retirada de proteção se o teste indicado executar e acusar o defeito. Erros de compilação e limites de tempo não contam.
